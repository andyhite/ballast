import BallastCore
import CryptoKit
import Foundation
import Observation
import Synchronization

/// One owner for the optional session. Capture `generation` before collecting evidence
/// and check it again before applying a delayed read. If pruning changed the generation,
/// reload with the new token. Nil means do not collect.
@Observable
final class SessionStore: Sendable {
  enum Problem: Error {
    case unreadable, newerVersion, keyUnavailable, readFailed
  }

  private struct State {
    var generation: UUID?
    var eraseFailed = false
    var replaceUnreadable = false
    var failedAt: Date?

    func canRead(at now: Date) -> Bool {
      guard let failedAt else { return true }
      return now < failedAt || now.timeIntervalSince(failedAt) >= 3600
    }

    // Until disk catches up, a clock change must not make discarded hints eligible again.
    var pendingPrune = Set<UUID>()
    // A read can cross the deadline for a queued save even if there is no file yet.
    var checkedThrough = Date.distantPast

    func isFresh(_ hint: SessionHint, at now: Date) -> Bool {
      hint.lastSeen <= now && hint.record.isFresh(at: max(now, checkedThrough))
    }

    mutating func fresh(_ saved: [SessionHint], at now: Date) -> [SessionHint] {
      let previous = pendingPrune.count
      let remaining = saved.filter { hint in
        if pendingPrune.contains(hint.id) { return false }
        if isFresh(hint, at: now) { return true }
        pendingPrune.insert(hint.id)
        return false
      }
      if pendingPrune.count != previous {
        checkedThrough = .distantPast
        generation = UUID()
      }
      return remaining
    }
  }

  private struct Session: Codable {
    let version: Int
    let hints: [SessionHint]

    init(hints: [SessionHint]) {
      version = 1
      self.hints = hints
    }

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      version = try fields.decode(Int.self, forKey: .version)
      // A later format need not have a hints array we understand.
      guard version <= 1 else { throw Problem.newerVersion }
      hints = try fields.decode([SessionHint].self, forKey: .hints)
    }
  }

  private let state: Mutex<State>
  private let file: SessionFile
  private let readFile: @Sendable (SymmetricKey) throws -> Data?
  private let loadKey: @Sendable () -> SymmetricKey?
  private let clock: @Sendable () -> Date
  // Settings reads only the notice, never waiting on file or keychain I/O.
  private let notice = Mutex<Problem?>(nil)
  private(set) var problem: Problem? {
    get {
      access(keyPath: \.problem)
      return notice.withLock { $0 }
    }
    set {
      guard notice.withLock({ $0 != newValue }) else { return }
      withMutation(keyPath: \.problem) { notice.withLock { $0 = newValue } }
    }
  }

  init(
    enabled: Bool = false, file: SessionFile = SessionFile(),
    readFile: (@Sendable (SymmetricKey) throws -> Data?)? = nil,
    loadKey: @escaping @Sendable () -> SymmetricKey? = { SessionKeyStore().load() },
    clock: @escaping @Sendable () -> Date = { Date() }
  ) {
    state = Mutex(State(generation: enabled ? UUID() : nil))
    self.file = file
    self.readFile = readFile ?? file.read
    self.loadKey = loadKey
    self.clock = clock
    state.withLock { _ in
      // A crash before rename leaves an uncommitted snapshot, even on the first save.
      try? file.discardStaging()
    }
  }

  var generation: UUID? {
    state.withLock { state in
      guard !state.eraseFailed, state.failedAt == nil || state.canRead(at: clock()) else {
        return nil
      }
      return state.generation
    }
  }
  var now: Date { clock() }

  @discardableResult
  func setEnabled(_ enabled: Bool) -> Bool {
    state.withLock { state in
      if !enabled { state.generation = nil }
      if !enabled || state.eraseFailed {
        guard erase(&state) else { return false }
      }
      if enabled && state.generation == nil { state.generation = UUID() }
      return true
    }
  }

  @discardableResult
  func clear() -> Bool {
    state.withLock { state in
      if state.generation != nil { state.generation = UUID() }
      return erase(&state)
    }
  }

  func evidenceKey() -> SymmetricKey? {
    state.withLock { state in
      let now = clock()
      guard state.generation != nil, !state.eraseFailed, state.canRead(at: now) else { return nil }
      return key(at: now, state: &state)
    }
  }

  private func erase(_ state: inout State) -> Bool {
    problem = nil
    state.replaceUnreadable = false
    state.failedAt = nil
    state.pendingPrune.removeAll()
    state.checkedThrough = .distantPast
    state.eraseFailed = (try? file.erase()) == nil
    return !state.eraseFailed
  }

  /// Optional data can never block ordinary adoption. Do not expose decoder or I/O errors.
  func load(_ generation: UUID) -> [SessionHint] {
    state.withLock { state in
      guard state.generation == generation, !state.eraseFailed else { return [] }
      let now = clock()
      guard let (key, saved) = snapshot(at: now, state: &state) else { return [] }
      let fresh = state.fresh(saved, at: now)
      persistPruning(fresh, using: key, state: &state)
      return fresh
    }
  }

  private func key(at now: Date, state: inout State) -> SymmetricKey? {
    guard let key = loadKey(), key.bitCount == 256 else {
      state.failedAt = now
      problem = .keyUnavailable
      return nil
    }
    return key
  }

  private func snapshot(at now: Date, state: inout State) -> (SymmetricKey, [SessionHint])? {
    state.checkedThrough = max(state.checkedThrough, now)
    guard state.canRead(at: now), let key = key(at: now, state: &state) else { return nil }
    state.failedAt = nil
    if state.replaceUnreadable {
      problem = .unreadable
      return (key, [])
    }
    do {
      let hints = try read(key)
      if problem == .readFailed || problem == .keyUnavailable { problem = nil }
      return (key, hints)
    } catch let failure as SessionFile.Failure where failure == .authentication {
      state.pendingPrune.removeAll()
      state.replaceUnreadable = true
      problem = .unreadable
      return (key, [])
    } catch Problem.newerVersion {
      state.generation = nil
      problem = .newerVersion
    } catch {
      state.failedAt = now
      problem = .readFailed
    }
    return nil
  }

  private func persistPruning(_ fresh: [SessionHint], using key: SymmetricKey, state: inout State) {
    if !state.pendingPrune.isEmpty, (try? write(fresh, key)) != nil {
      state.pendingPrune.removeAll()
    }
  }

  /// `verified` is in live Space order. Omission, including an entire app quitting,
  /// never implies an individual close. A successful save supersedes older queued work.
  func save(_ verified: [SessionHint], closed: Set<UUID> = [], generation: UUID) -> Bool {
    checkpoint(verified, closed: closed, generation: generation) != nil
  }

  /// Return the new token under the lock: a concurrent clear must not be mistaken for our save.
  func checkpoint(_ verified: [SessionHint], closed: Set<UUID>, generation: UUID) -> UUID? {
    state.withLock { state in
      guard state.generation == generation, !state.eraseFailed, valid(verified) else {
        return nil
      }
      let now = clock()
      // A failed first write can leave expired evidence only in the caller's retry queue.
      let incomingFresh = verified.allSatisfy { state.isFresh($0, at: now) }
      if !incomingFresh { state.generation = UUID() }
      guard let (key, saved) = snapshot(at: now, state: &state) else { return nil }
      let pending = state.fresh(saved, at: now)
      guard incomingFresh else {
        state.checkedThrough = .distantPast
        persistPruning(pending, using: key, state: &state)
        return nil
      }
      let next = SessionHint.merging(verified, pending: pending, closed: closed)
      guard next.count <= SessionEvidence.windowLimit else {
        persistPruning(pending, using: key, state: &state)
        return nil
      }
      if next != saved || state.replaceUnreadable {
        guard (try? write(next, key)) != nil else { return nil }
        state.replaceUnreadable = false
      }
      state.pendingPrune.removeAll()
      state.checkedThrough = .distantPast
      state.generation = UUID()
      return state.generation
    }
  }

  private func valid(_ hints: [SessionHint]) -> Bool {
    let limit = SessionEvidence.windowLimit
    guard hints.count <= limit else { return false }
    var ids = Set<UUID>()
    return hints.allSatisfy { $0.isValid(limit: limit) && ids.insert($0.id).inserted }
  }

  private func read(_ key: SymmetricKey) throws -> [SessionHint] {
    guard let bytes = try readFile(key) else { return [] }
    let session = try JSONDecoder().decode(Session.self, from: bytes)
    guard session.version == 1, valid(session.hints) else {
      throw SessionFile.Failure(reason: "invalid session")
    }
    return session.hints
  }

  private func write(_ hints: [SessionHint], _ key: SymmetricKey) throws {
    if hints.isEmpty { return try file.erase() }
    try file.replace(JSONEncoder().encode(Session(hints: hints)), using: key)
  }
}
