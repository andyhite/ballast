import BallastCore
import CryptoKit
import Foundation
import Synchronization

/// One owner for the optional session. Capture `generation` before collecting evidence
/// and check it again before applying a delayed read. If pruning changed the generation,
/// reload with the new token. Nil means do not collect.
final class SessionStore: Sendable {
  private struct State {
    var generation: UUID?
    var eraseFailed = false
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
  }

  private let state: Mutex<State>
  private let file: SessionFile
  private let loadKey: @Sendable () -> SymmetricKey?
  private let clock: @Sendable () -> Date

  init(
    enabled: Bool = false, file: SessionFile = SessionFile(),
    loadKey: @escaping @Sendable () -> SymmetricKey? = { SessionKeyStore().load() },
    clock: @escaping @Sendable () -> Date = { Date() }
  ) {
    state = Mutex(State(generation: enabled ? UUID() : nil))
    self.file = file
    self.loadKey = loadKey
    self.clock = clock
    state.withLock { _ in
      // A crash before rename leaves an uncommitted snapshot, even on the first save.
      try? file.discardStaging()
    }
  }

  var generation: UUID? { state.withLock { $0.eraseFailed ? nil : $0.generation } }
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

  private func erase(_ state: inout State) -> Bool {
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

  private func snapshot(at now: Date, state: inout State) -> (SymmetricKey, [SessionHint])? {
    state.checkedThrough = max(state.checkedThrough, now)
    guard let key = loadKey(), key.bitCount == 256, let saved = try? read(key) else {
      return nil
    }
    return (key, saved)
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
      if next != saved {
        guard (try? write(next, key)) != nil else { return nil }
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
    guard let bytes = try file.read(using: key) else { return [] }
    let session = try JSONDecoder().decode(Session.self, from: bytes)
    guard session.version == 1, valid(session.hints) else {
      throw SessionFile.Failure(reason: "invalid session")
    }
    return session.hints
  }

  private func write(_ hints: [SessionHint], _ key: SymmetricKey) throws {
    if hints.isEmpty { return try file.erase() }
    try file.replace(JSONEncoder().encode(Session(version: 1, hints: hints)), using: key)
  }
}
