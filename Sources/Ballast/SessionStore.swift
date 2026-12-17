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
    case unreadable, newerVersion, keyUnavailable, readFailed, writeFailed
  }

  private struct State {
    var generation: UUID?
    var eraseFailed = false
    var replaceUnreadable = false
    // Reused across ordinary saves; dropped on clear, disable and any failure. Never logged or persisted.
    var cachedKey: SymmetricKey?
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

  // Remember ordinary placements and user edits during a retry delay, not new evidence.
  var trackingGeneration: UUID? { state.withLock { $0.generation } }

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
  func setEnabled(_ enabled: Bool, keyAvailable: Bool = true) -> Bool {
    state.withLock { state in
      if !enabled { state.generation = nil }
      if !enabled || state.eraseFailed {
        guard erase(&state) else { return false }
      }
      if enabled && state.generation == nil { state.generation = UUID() }
      if enabled && !keyAvailable {
        state.cachedKey = nil
        state.failedAt = clock()
        problem = .keyUnavailable
      }
      return true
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
    state.cachedKey = nil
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
      if !state.pendingPrune.isEmpty {
        _ = persist(fresh, using: key, at: now, state: &state)
      }
      return fresh
    }
  }

  private func key(at now: Date, state: inout State) -> SymmetricKey? {
    if let cached = state.cachedKey { return cached }
    guard let key = loadKey(), key.bitCount == 256 else {
      state.failedAt = now
      problem = .keyUnavailable
      return nil
    }
    state.cachedKey = key
    return key
  }

  private func snapshot(at now: Date, state: inout State, saving: Bool = false)
    -> (SymmetricKey, [SessionHint])?
  {
    state.checkedThrough = max(state.checkedThrough, now)
    guard state.canRead(at: now), let key = key(at: now, state: &state) else { return nil }
    state.failedAt = nil
    // Before replacing an unreadable file, check that the path still holds one.
    if state.replaceUnreadable && !saving && problem == .unreadable { return (key, []) }
    do {
      let hints = try read(key)
      state.replaceUnreadable = false
      if problem == .readFailed || problem == .keyUnavailable { problem = nil }
      return (key, hints)
    } catch let failure as SessionFile.Failure where failure == .unreadable {
      state.pendingPrune.removeAll()
      state.replaceUnreadable = true
      state.cachedKey = nil
      if problem != .writeFailed { problem = .unreadable }
      return (key, [])
    } catch Problem.newerVersion {
      state.generation = nil
      state.cachedKey = nil
      problem = .newerVersion
    } catch {
      state.failedAt = now
      state.cachedKey = nil
      problem = .readFailed
    }
    return nil
  }

  private func persist(
    _ hints: [SessionHint], using key: SymmetricKey, at now: Date, state: inout State
  ) -> Bool {
    do {
      if hints.isEmpty {
        try file.erase()
      } else {
        try file.replace(JSONEncoder().encode(Session(hints: hints)), using: key)
      }
      state.pendingPrune.removeAll()
      state.replaceUnreadable = false
      if problem == .writeFailed { problem = nil }
      return true
    } catch {
      state.failedAt = now
      state.cachedKey = nil
      problem = .writeFailed
      return false
    }
  }

  /// `verified` is in live Space order. Omission, including an entire app quitting,
  /// never implies an individual close. A successful save supersedes older queued work.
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
      guard let (key, saved) = snapshot(at: now, state: &state, saving: true) else { return nil }
      let pending = state.fresh(saved, at: now)
      guard incomingFresh else {
        state.checkedThrough = .distantPast
        if !state.pendingPrune.isEmpty {
          _ = persist(pending, using: key, at: now, state: &state)
        }
        return nil
      }
      let next = SessionHint.merging(verified, pending: pending, closed: closed)
      if next != saved || state.replaceUnreadable {
        guard persist(next, using: key, at: now, state: &state) else { return nil }
      }
      state.checkedThrough = .distantPast
      state.generation = UUID()
      return state.generation
    }
  }

  private func valid(_ hints: [SessionHint]) -> Bool {
    let limit = SessionHint.windowLimit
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
}
