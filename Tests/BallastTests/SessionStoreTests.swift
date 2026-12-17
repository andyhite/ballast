import BallastCore
import CryptoKit
import Darwin
import Foundation
import Observation
import Synchronization
import Testing

@testable import Ballast

@Suite final class SessionStoreTests: Sendable {
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let key = SymmetricKey(data: Data(repeating: 7, count: 32))
  private let start = Date(timeIntervalSince1970: 1_800_000_000)
  private let week: TimeInterval = 7 * 24 * 60 * 60
  private let elapsed = Mutex<TimeInterval>(0)
  private let spaces = Configuration.defaults.spaceOrder

  private var file: SessionFile { SessionFile(url: directory.appending(path: "Session/latest")) }

  deinit { try? FileManager.default.removeItem(at: directory) }

  private func launch() -> SessionStore {
    SessionStore(
      enabled: true, file: file, loadKey: { [key] in key },
      clock: { [self] in start.addingTimeInterval(elapsed.withLock { $0 }) })
  }

  private func hint(_ document: String, id: UUID = UUID(), seen: TimeInterval = 0, space: Int = 0)
    -> SessionHint
  {
    let bundle = "org.example.Editor"
    let identity = SessionMatcher.Identity(
      app: SessionEvidence.fingerprint(.app, bundle: bundle, key: key),
      document: SessionEvidence.fingerprint(.document, bundle: bundle, value: document, key: key))
    return SessionHint(
      id: id, identity: identity, space: spaces[space], floating: true,
      lastSeen: start.addingTimeInterval(seen))
  }

  @Test func onlyApprovedFieldsCrossTheBoundary() throws {
    let store = launch()
    let document = "/Users/synthetic/Private Document.pdf"
    let plain = hint(document)
    let durable = SessionEvidence.fingerprint(
      .durableWindow, bundle: "org.example.Editor", value: "private-ax-id", key: key)
    let identity = SessionMatcher.Identity(
      app: plain.record.identity.app, window: .durable(durable))
    let named = SessionHint(
      id: UUID(), identity: identity, space: spaces[1], floating: false, lastSeen: start,
      nickname: "Private label", group: .init(id: UUID(), rank: 2, selected: true),
      width: 1.0 / 3, height: 0.75)
    let token = try #require(store.generation)
    #expect(store.checkpoint([plain, named], closed: [], generation: token) != nil)
    let restarted = launch()
    let restored = restarted.load(try #require(restarted.generation))
    #expect(restored == [plain, named])
    #expect(restored.map(\.record) == [plain.record, named.record])
    #expect(!String(reflecting: restored).contains("Private label"))
    #expect(Mirror(reflecting: named).children.isEmpty)
    let bytes = try Data(contentsOf: file.url)
    #expect(bytes.range(of: Data("Private label".utf8)) == nil)
    #expect(bytes.range(of: durable) == nil)
    let decoded = try #require(try file.read(using: key))
    let json = try #require(try JSONSerialization.jsonObject(with: decoded) as? [String: Any])
    #expect(Set(json.keys) == ["version", "hints"])
    let hints = try #require(json["hints"] as? [[String: Any]])
    let base: Set<String> = ["id", "app", "spaceID", "floating", "lastSeen"]
    #expect(Set(hints[0].keys) == base.union(["document"]))
    #expect(
      Set(hints[1].keys) == base.union(["durableWindow", "nickname", "group", "width", "height"]))
    let text = String(decoding: decoded, as: UTF8.self)
    for secret in ["Private Document", "org.example.Editor", "private-ax-id", "Users"] {
      #expect(!text.contains(secret))
    }
    #expect(!text.contains(key.withUnsafeBytes { Data($0).base64EncodedString() }))
  }

  @Test func partialSavesSurviveTwoInterruptionsWithoutRenewingMissingMembers() throws {
    let a = hint("a")
    let b = hint("b")
    let c = hint("c")
    let initial = launch()
    let first = try #require(initial.generation)
    #expect(initial.checkpoint([a, b, c], closed: [], generation: first) != nil)
    elapsed.withLock { $0 = 100 }
    let partial = launch()
    let second = try #require(partial.generation)
    let returned = hint("c", id: c.id, seen: 100)
    let new = hint("d", seen: 100)
    #expect(partial.checkpoint([returned, new], closed: [], generation: second) != nil)
    let retry = launch()
    let third = try #require(retry.generation)
    #expect(retry.load(third) == [a, b, returned, new])
    elapsed.withLock { $0 = week - 0.001 }
    let again = hint("a", id: a.id, seen: 200)
    #expect(retry.checkpoint([again, returned, new], closed: [], generation: third) != nil)
    let final = launch()
    let last = try #require(final.generation)
    for _ in 0..<3 { #expect(final.load(last) == [again, b, returned, new]) }
    elapsed.withLock { $0 = week }
    #expect(final.load(last) == [again, returned, new])
    elapsed.withLock { $0 = week - 1 }
    #expect(final.checkpoint([b], closed: [], generation: last) == nil)
    let current = try #require(final.generation)
    #expect(final.load(current) == [again, returned, new])
    let rollback = launch()
    #expect(rollback.load(try #require(rollback.generation)) == [again, returned, new])
    elapsed.withLock { $0 = week + 200 }
    #expect(final.load(current).isEmpty)
    #expect(try file.read(using: key) == nil)
  }

  @Test(arguments: [false, true])
  func rollbackCannotReplayExpiredObservations(saveFirst: Bool) throws {
    let store = launch()
    let original = [hint("a"), hint("b"), hint("c")]
    let token = try #require(store.generation)
    let retry = try #require(store.checkpoint(original, closed: [], generation: token))
    elapsed.withLock { $0 = week - 0.001 }
    #expect(store.load(retry) == original)
    elapsed.withLock { $0 = week }
    if saveFirst {
      #expect(store.checkpoint(original, closed: [], generation: retry) == nil)
    } else {
      #expect(store.load(retry).isEmpty)
    }
    #expect(try file.read(using: key) == nil)
    elapsed.withLock { $0 = week - 1 }
    #expect(store.checkpoint(original, closed: [], generation: retry) == nil)
    let restarted = launch()
    let loaded = restarted.load(try #require(restarted.generation))
    #expect(loaded.isEmpty)
    expectOrdinaryAdoption(of: original[0], among: loaded)
  }

  @Test(arguments: [false, true], [false, true])
  func failedFirstWriteCannotBeReplayedAfterExpiry(keepPeer: Bool, saving: Bool) throws {
    let store = launch()
    let a = hint("a")
    let peers = keepPeer ? [hint("b", seen: 100)] : []
    elapsed.withLock { $0 = 100 }
    let parent = file.url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    if keepPeer {
      let token = try #require(store.generation)
      #expect(store.checkpoint(peers, closed: [], generation: token) != nil)
    }
    let retry = try #require(store.generation)
    try #require(chmod(parent.path, 0o500) == 0)
    defer { chmod(parent.path, 0o700) }
    #expect(store.checkpoint([a], closed: [], generation: retry) == nil)
    try #require(chmod(parent.path, 0o700) == 0)
    #expect(store.generation == nil)
    elapsed.withLock { $0 += 3600 }
    #expect(store.generation == retry)
    #expect(store.load(retry) == peers)

    elapsed.withLock { $0 = week }
    if saving {
      #expect(store.checkpoint([a], closed: [], generation: retry) == nil)
      #expect(store.generation != retry)
    } else {
      #expect(store.load(retry) == peers)
    }
    elapsed.withLock { $0 = week - 1 }
    #expect(store.checkpoint([a], closed: [], generation: retry) == nil)
    let restarted = launch()
    let loaded = restarted.load(try #require(restarted.generation))
    #expect(loaded == peers)
    expectOrdinaryAdoption(of: a, among: loaded)
  }

  @Test(arguments: [false, true], [false, true])
  func unavailableSessionCannotBypassExpiry(missingKey: Bool, saving: Bool) throws {
    let store = SessionStore(
      enabled: true, file: file,
      loadKey: { [self] in missingKey && elapsed.withLock({ $0 == week }) ? nil : key },
      clock: { [self] in start.addingTimeInterval(elapsed.withLock { $0 }) })
    let a = hint("a")
    let b = hint("b", seen: 100)
    let c = hint("c")
    elapsed.withLock { $0 = 100 }
    // Start the unavailable reader cold: a running store already holds the key used to save.
    let writer = launch()
    let token = try #require(writer.generation)
    try #require(writer.checkpoint([b, c], closed: [], generation: token) != nil)
    let retry = try #require(store.generation)
    elapsed.withLock { $0 = week }
    if !missingKey { try #require(chmod(file.url.path, 0) == 0) }
    if saving {
      #expect(store.checkpoint([a], closed: [], generation: retry) == nil)
      #expect(store.generation != retry)
    } else {
      #expect(store.load(retry).isEmpty)
    }
    #expect(store.problem == (missingKey ? .keyUnavailable : .readFailed))
    if !missingKey { try #require(chmod(file.url.path, 0o600) == 0) }
    elapsed.withLock { $0 = week - 1 }
    #expect(store.checkpoint([a], closed: [], generation: retry) == nil)
    #expect(store.load(try #require(store.generation)) == [b])
    let restarted = launch()
    let loaded = restarted.load(try #require(restarted.generation))
    #expect(loaded == [b])
    expectOrdinaryAdoption(of: a, among: loaded)
    expectOrdinaryAdoption(of: c, among: loaded)
  }

  @Test(arguments: [false, true], [false, true])
  func failedPruningSurvivesRollback(keepPeer: Bool, saveFirst: Bool) throws {
    let store = launch()
    let expired = hint("a")
    let peers = keepPeer ? [hint("b", seen: 100)] : []
    elapsed.withLock { $0 = 100 }
    let original = [expired] + peers
    let token = try #require(store.generation)
    let retry = try #require(store.checkpoint(original, closed: [], generation: token))
    let bytes = try Data(contentsOf: file.url)
    let parent = file.url.deletingLastPathComponent().path
    try #require(chmod(parent, 0o500) == 0)
    defer { chmod(parent, 0o700) }
    elapsed.withLock { $0 = week }
    if saveFirst {
      #expect(store.checkpoint([], closed: [], generation: retry) == nil)
    } else {
      #expect(store.load(retry) == peers)
    }
    #expect(try Data(contentsOf: file.url) == bytes)
    #expect(store.problem == .writeFailed)
    elapsed.withLock { $0 = week - 3601 }
    #expect(store.checkpoint(original, closed: [], generation: retry) == nil)
    let current = try #require(store.generation)
    #expect(store.load(current) == peers)
    #expect(store.generation == nil)
    elapsed.withLock { $0 = week - 1 }

    try #require(chmod(parent, 0o700) == 0)
    if saveFirst {
      #expect(store.checkpoint([], closed: [], generation: current) != nil)
    } else {
      let loaded = store.load(current)
      #expect(loaded == peers)
      expectOrdinaryAdoption(of: expired, among: loaded)
    }
    let restarted = launch()
    #expect(restarted.load(try #require(restarted.generation)) == peers)
    #expect(FileManager.default.fileExists(atPath: file.url.path) == keepPeer)
  }

  private func expectOrdinaryAdoption(of expired: SessionHint, among loaded: [SessionHint]) {
    let window = WindowKey(pid: 55, started: 12, number: 44)
    let rule = Adoption.place(space: spaces[1], floating: false)
    let arrival = SessionMatcher.Arrival(
      key: window, identity: expired.record.identity, placement: .ordinary(rule))
    let plan = SessionMatcher.plan(
      records: loaded.map(\.record), arrivals: [arrival], completeApps: [arrival.identity.app],
      spaces: Set(spaces), now: start.addingTimeInterval(week - 1))
    #expect(plan.decisions[window] == .adopt(rule))
  }

  @Test func restartDiscardsInterruptedFirstSaveEvenIfNextSaveIsEmpty() throws {
    let store = launch()
    let initial = try #require(store.generation)
    #expect(store.checkpoint([hint("a")], closed: [], generation: initial) != nil)
    let pending = directory.appending(path: "Session/.latest.pending")
    try FileManager.default.moveItem(at: file.url, to: pending)
    elapsed.withLock { $0 = week + 1 }
    let restarted = launch()
    #expect(!FileManager.default.fileExists(atPath: pending.path))
    let token = try #require(restarted.generation)
    #expect(restarted.load(token).isEmpty)
    #expect(restarted.checkpoint([], closed: [], generation: token) != nil)
    let parent = pending.deletingLastPathComponent()
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
  }

  @Test func restartDiscardsInterruptedReplacementButKeepsCommittedSession() throws {
    let store = launch()
    let committed = hint("a")
    let initial = try #require(store.generation)
    #expect(store.checkpoint([committed], closed: [], generation: initial) != nil)
    let bytes = try Data(contentsOf: file.url)
    let pending = directory.appending(path: "Session/.latest.pending")
    try FileManager.default.copyItem(at: file.url, to: pending)
    let restarted = launch()
    #expect(!FileManager.default.fileExists(atPath: pending.path))
    #expect(try Data(contentsOf: file.url) == bytes)
    #expect(restarted.load(try #require(restarted.generation)) == [committed])
  }

  @Test func futureEvidenceCannotBeRedatedByRollbackOrRetry() throws {
    let store = launch()
    let a = hint("a")
    #expect(store.checkpoint([a], closed: [], generation: try #require(store.generation)) != nil)
    elapsed.withLock { $0 = -1 }
    let token = try #require(store.generation)
    #expect(store.checkpoint([a], closed: [], generation: token) == nil)
    #expect(store.load(token).isEmpty)
    elapsed.withLock { $0 = 10 }
    #expect(store.checkpoint([a], closed: [], generation: token) == nil)
    #expect(store.load(try #require(store.generation)).isEmpty)
  }

  @Test func omissionAndAppExitAreNotIndividualClosures() throws {
    let store = launch()
    let a = hint("a")
    let b = hint("b")
    let c = hint("c")
    let initial = try #require(store.generation)
    let first = try #require(store.checkpoint([a, b, c], closed: [], generation: initial))
    let second = try #require(store.checkpoint([a], closed: [], generation: first))
    let token = try #require(store.checkpoint([], closed: [], generation: second))
    #expect(store.load(token) == [a, b, c])
    #expect(store.checkpoint([a, b], closed: [b.id], generation: token) != nil)
    #expect(store.checkpoint([b], closed: [], generation: token) == nil)
    let next = launch()
    #expect(next.load(try #require(next.generation)) == [a, c])
  }

  @Test func movingAnAnchorDoesNotMoveItsMissingNeighbors() throws {
    let a = hint("a")
    let b = hint("b")
    let c = hint("c")
    let d = hint("d", space: 1)
    let store = launch()
    let initial = try #require(store.generation)
    let token = try #require(store.checkpoint([a, b, c, d], closed: [], generation: initial))
    let moved = hint("a", id: a.id, space: 1)
    let next = try #require(store.checkpoint([c, d, moved], closed: [], generation: token))
    let hints = store.load(next)
    #expect(hints.filter { $0.space == spaces[0] } == [b, c])
    #expect(hints.filter { $0.space == spaces[1] } == [d, moved])
  }

  @Test @MainActor func optOutAndClearRejectDelayedWorkEvenAfterReenable() throws {
    let store = SessionStore(
      file: file, loadKey: { [key] in key }, clock: { [start] in start })
    #expect(store.generation == nil)
    let preferences = SessionSandbox().resume(store)
    let a = hint("a")
    let token = try #require(store.generation)
    let beforeClear = try #require(store.checkpoint([a], closed: [], generation: token))
    #expect(store.load(beforeClear) == [a])
    preferences.clear()
    #expect(preferences.cleared)
    #expect(try file.read(using: key) == nil)
    #expect(store.checkpoint([a], closed: [], generation: beforeClear) == nil)
    let b = hint("b")
    #expect(store.checkpoint([b], closed: [], generation: try #require(store.generation)) != nil)
    #expect(store.load(beforeClear).isEmpty)
    let beforeDisable = try #require(store.generation)
    preferences.setEnabled(false)
    #expect(store.generation == nil)
    #expect(store.load(beforeDisable).isEmpty)
    #expect(store.checkpoint([a], closed: [], generation: beforeDisable) == nil)
    preferences.setEnabled(true)
    #expect(store.generation != nil)
    #expect(store.checkpoint([a], closed: [], generation: beforeDisable) == nil)
    #expect(try file.read(using: key) == nil)
  }

  @Test @MainActor func disabledStoreDoesNotAskForKeysAndFailedEraseBlocksReuse() throws {
    let store = SessionStore(
      file: file,
      loadKey: {
        Issue.record("Unexpected credential access")
        return nil
      })
    let token = UUID()
    #expect(store.load(token).isEmpty)
    #expect(store.checkpoint([hint("a")], closed: [], generation: token) == nil)
    try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: true)
    let preferences = SessionSandbox().resume(store)
    let current = try #require(store.generation)
    preferences.clear()
    #expect(!preferences.cleared && preferences.error != nil)
    #expect(store.generation == nil)
    #expect(store.load(current).isEmpty)
    #expect(!store.setEnabled(false))
    #expect(!store.setEnabled(true))
    try FileManager.default.removeItem(at: file.url)
    #expect(store.setEnabled(true))
    #expect(store.generation != nil)
  }

  @Test func excessMissingWindowsAreEvictedByAgeWithoutReorderingSurvivors() throws {
    let store = launch()
    let missing = (0..<200).map { hint("missing-\($0)", seen: -Double(($0 * 17) % 200)) }
    let live = (0..<100).map { hint("live-\($0)", seen: -300) }
    let first = try #require(store.generation)
    let token = try #require(store.checkpoint(missing, closed: [], generation: first))
    let saved = try #require(store.checkpoint(live, closed: [], generation: token))
    let newest = missing.filter { $0.lastSeen > start.addingTimeInterval(-156) }
    #expect(store.load(saved) == newest + live)
  }

  @Test func invalidOrExcessiveSnapshotsLeaveTheLastSessionIntact() throws {
    let store = launch()
    let a = hint("a")
    #expect(store.checkpoint([a], closed: [], generation: try #require(store.generation)) != nil)
    let token = try #require(store.generation)
    let bytes = try Data(contentsOf: file.url)
    let unresolved = SessionHint(
      id: UUID(), identity: .init(app: a.record.identity.app), space: spaces[0], floating: false,
      lastSeen: start)
    let limit = (0..<SessionHint.windowLimit).map { hint(String($0)) }
    #expect(store.checkpoint([unresolved], closed: [], generation: token) == nil)
    #expect(store.checkpoint([a, a], closed: [], generation: token) == nil)
    #expect(store.checkpoint(limit + [a], closed: [], generation: token) == nil)
    #expect(try Data(contentsOf: file.url) == bytes)
    #expect(store.load(token) == [a])
    let full = try #require(store.checkpoint(limit, closed: [], generation: token))
    #expect(store.load(full) == limit)
  }

  @Test(arguments: [nil, 10, SessionFile.maxPlaintext + 29])
  @MainActor func unreadableReportsOnceAndNextSaveRestoresNormally(size: Int?) throws {
    let box = SessionSandbox()
    let preferences = box.launch()
    preferences.setEnabled(true)
    if let size {
      try FileManager.default.createDirectory(
        at: box.file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(count: size).write(to: box.file.url)
    } else {
      try box.file.replace(Data(#"{"version":1,"hints":[]}"#.utf8), using: key)
    }
    let bytes = try Data(contentsOf: box.file.url)
    let store = preferences.store
    let token = try #require(store.generation)
    #expect(store.load(token).isEmpty)
    #expect(preferences.error?.contains("on this Mac") == true)
    #expect(try Data(contentsOf: box.file.url) == bytes)
    let changes = Mutex(0)
    withObservationTracking {
      _ = preferences.error
    } onChange: {
      changes.withLock { $0 += 1 }
    }
    #expect(store.load(token).isEmpty)
    let next = try box.save(store)
    #expect(store.load(next).first?.nickname == "Private label")
    #expect(changes.withLock { $0 } == 0)
    let reopened = box.launch()
    #expect(reopened.store.load(try #require(reopened.store.generation)).count == 1)
    #expect(reopened.error == nil)
  }

  @Test func unsafePathsCannotReplaceEvenAnUnreadableSnapshot() throws {
    let target = directory.appending(path: "target")
    try FileManager.default.createDirectory(
      at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: target)
    for kind in [S_IFLNK, S_IFDIR, S_IFIFO] {
      let store = launch()
      let token = try #require(store.generation)
      try Data(count: 10).write(to: file.url)
      #expect(store.load(token).isEmpty)
      #expect(store.problem == .unreadable)
      try FileManager.default.removeItem(at: file.url)
      switch kind {
      case S_IFLNK:
        try FileManager.default.createSymbolicLink(at: file.url, withDestinationURL: target)
      case S_IFDIR:
        try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: false)
      default:
        try #require(mkfifo(file.url.path, 0o600) == 0)
      }
      #expect(store.checkpoint([hint("a")], closed: [], generation: token) == nil)
      #expect(store.problem == .readFailed)
      var info = stat()
      try #require(lstat(file.url.path, &info) == 0)
      #expect(info.st_mode & S_IFMT == kind)
      #expect(try Data(contentsOf: target) == Data("keep".utf8))
      try FileManager.default.removeItem(at: file.url)
    }
  }

  @Test func failedWritesStopAcrossTenPublishesAndRetryAfterAnHour() throws {
    let counts = Mutex((keys: 0, files: 0))
    let store = SessionStore(
      enabled: true, file: file,
      readFile: { [self] key in
        counts.withLock { $0.files += 1 }
        return try file.read(using: key)
      },
      loadKey: { [key] in
        counts.withLock { $0.keys += 1 }
        return key
      }, clock: { [self] in start.addingTimeInterval(elapsed.withLock { $0 }) })
    let parent = file.url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try #require(chmod(parent.path, 0o500) == 0)
    defer { chmod(parent.path, 0o700) }
    let token = try #require(store.generation)
    let live = [hint("a")]
    #expect(store.checkpoint(live, closed: [], generation: token) == nil)
    #expect(store.problem == .writeFailed)
    try #require(chmod(parent.path, 0o700) == 0)
    for _ in 0..<10 {
      elapsed.withLock { $0 += 2 }
      #expect(store.generation == nil)
      #expect(store.evidenceKey() == nil)
      #expect(store.checkpoint(live, closed: [], generation: token) == nil)
    }
    elapsed.withLock { $0 = 3599 }
    #expect(store.load(token).isEmpty)
    #expect(counts.withLock { $0.keys == 1 && $0.files == 1 })
    elapsed.withLock { $0 = 3600 }
    #expect(store.load(token).isEmpty)
    #expect(store.problem == .writeFailed)
    let retry = try #require(store.checkpoint(live, closed: [], generation: token))
    #expect(store.problem == nil)
    #expect(store.load(retry) == live)
    #expect(counts.withLock { $0.keys == 2 })
  }

  @Test(arguments: [false, true])
  @MainActor func failedReadsStopAcrossTenPublishes(newer: Bool) throws {
    let box = SessionSandbox()
    box.defaults.set("on", forKey: "sessionRestoration")
    try file.replace(Data(#"{"version":2,"windows":{}}"#.utf8), using: key)
    let bytes = try Data(contentsOf: file.url)
    let counts = Mutex((keys: 0, files: 0))
    let store = SessionStore(
      file: file,
      readFile: { [self] key in
        counts.withLock { $0.files += 1 }
        return try file.read(using: key)
      },
      loadKey: { [key] in
        counts.withLock { $0.keys += 1 }
        return newer ? key : nil
      }, clock: { [start] in start })
    let preferences = SessionPreferences(
      defaults: box.defaults, store: store, provision: { box.keys.store.provision() != nil },
      resetKey: { box.keys.store.reset() })
    let token = try #require(store.generation)
    #expect(store.load(token).isEmpty)
    #expect(preferences.error?.contains(newer ? "newer version" : "session key") == true)
    for _ in 0..<10 {
      #expect(store.generation == nil)
      #expect(store.evidenceKey() == nil)
      #expect(store.checkpoint([hint("a")], closed: [], generation: token) == nil)
    }
    #expect(counts.withLock { $0.keys == 1 && $0.files == (newer ? 1 : 0) })
    #expect(try Data(contentsOf: file.url) == bytes)
  }

  @Test @MainActor func clearAndDisableDropTheKey() throws {
    let loads = Mutex(0)
    let store = SessionStore(
      enabled: true, file: file,
      loadKey: { [key] in
        loads.withLock { $0 += 1 }
        return key
      }, clock: { [start] in start })
    let preferences = SessionSandbox().resume(store)
    #expect(store.evidenceKey() != nil)
    #expect(store.evidenceKey() != nil)
    #expect(loads.withLock { $0 } == 1)
    preferences.clear()
    #expect(preferences.cleared)
    #expect(store.evidenceKey() != nil)
    #expect(loads.withLock { $0 } == 2)
    preferences.setEnabled(false)
    preferences.setEnabled(true)
    #expect(store.evidenceKey() != nil)
    #expect(loads.withLock { $0 } == 3)
  }

  @Test func readFailureDropsTheKeyUntilTheRetryDelayPasses() throws {
    let loads = Mutex(0)
    let failing = Mutex(true)
    let store = SessionStore(
      enabled: true, file: file,
      readFile: { _ in
        if failing.withLock({ $0 }) { throw SessionFile.Failure(reason: "synthetic read failure") }
        return nil
      },
      loadKey: { [key] in
        loads.withLock { $0 += 1 }
        return key
      }, clock: { [self] in start.addingTimeInterval(elapsed.withLock { $0 }) })
    let token = try #require(store.generation)
    #expect(store.load(token).isEmpty)
    #expect(store.problem == .readFailed)
    failing.withLock { $0 = false }
    elapsed.withLock { $0 = 3600 }
    #expect(store.load(token).isEmpty)
    #expect(store.problem == nil)
    #expect(loads.withLock { $0 } == 2)
  }

  @Test @MainActor func optionalFailuresNeverBlockAdoptionOrTouchEmergencyRecovery() throws {
    let recovery = RecoveryStore(url: directory.appending(path: "recovery.json"))
    let window = WindowKey(pid: 4, started: 10, number: 9)
    var state = RecoveryState()
    state.hidden = [.init(window: window, restore: CGRect(x: 1, y: 2, width: 640, height: 480))]
    try recovery.save(state)
    let original = try Data(contentsOf: recovery.url)
    let a = hint("a")
    let store = launch()
    #expect(store.checkpoint([a], closed: [], generation: try #require(store.generation)) != nil)
    let bytes = try Data(contentsOf: file.url)
    let missing = SessionStore(enabled: true, file: file, loadKey: { nil })
    let absent = try #require(missing.generation)
    #expect(missing.load(absent).isEmpty)
    #expect(missing.checkpoint([hint("b")], closed: [], generation: absent) == nil)
    #expect(try Data(contentsOf: file.url) == bytes)
    let item = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
    let rule = Adoption.place(space: spaces[1], floating: false)
    let arrival = SessionMatcher.Arrival(
      key: window, identity: a.record.identity, placement: .ordinary(rule))
    let parent = file.url.deletingLastPathComponent().path
    try #require(chmod(parent, 0o500) == 0)
    defer { chmod(parent, 0o700) }
    let current = try #require(store.generation)
    #expect(store.checkpoint([hint("b")], closed: [], generation: current) == nil)
    #expect(store.problem == .writeFailed)
    expectOrdinaryAdoption(of: a, among: store.load(current))
    #expect(try Data(contentsOf: file.url) == bytes)
    try #require(chmod(parent, 0o700) == 0)
    for (version, fields) in [
      (2, item), (1, [:]), (1, item.merging(["width": 1.1]) { $1 }),
      (1, item.merging(["app": "AA=="]) { $1 }),
      (1, item.merging(["nickname": String(repeating: "x", count: 4097)]) { $1 }),
    ] {
      let data = try JSONSerialization.data(withJSONObject: ["version": version, "hints": [fields]])
      try file.replace(data, using: key)
      let sealed = try Data(contentsOf: file.url)
      let store = launch()
      let token = try #require(store.generation)
      let loaded = store.load(token)
      #expect(loaded.isEmpty)
      let plan = SessionMatcher.plan(
        records: loaded.map(\.record), arrivals: [arrival], completeApps: [arrival.identity.app],
        spaces: Set(spaces), now: start)
      #expect(plan.decisions[window] == .adopt(rule))
      #expect(store.checkpoint([a], closed: [], generation: token) == nil)
      #expect(try file.read(using: key) == data)
      #expect(try Data(contentsOf: file.url) == sealed)
    }
    let preferences = SessionSandbox().resume(store)
    preferences.clear()
    #expect(preferences.cleared)
    preferences.setEnabled(false)
    #expect(preferences.error == nil)
    #expect(try Data(contentsOf: recovery.url) == original)
    #expect(try recovery.load() == state)
  }
}
