import CoreGraphics
import Foundation
import Testing

@testable import BallastCore

private func tempURL() -> URL {
  FileManager.default.temporaryDirectory
    .appending(path: "ballast-\(UUID().uuidString)/config.json")
}

private func window(_ n: Int) -> WindowID { WindowID(pid: 1, number: n) }
private func key(_ n: Int) -> WindowKey { WindowKey(pid: 1, started: 1, number: n) }
private func space(_ n: UInt64) -> SpaceID { SpaceID(rawValue: n) }

@Suite struct ConfigurationReloadTests {
  @Test func externalEditHoldsSettingsSaveUntilReadAgain() throws {
    var store = ConfigurationStore(url: tempURL())
    try store.load()
    var external = Configuration.defaults
    external.renameSpace(space(1), to: "Mail")
    // An editor that replaces the file: a new file renamed over the old one.
    try external.encoded().write(to: store.url, options: .atomic)
    let onDisk = try Data(contentsOf: store.url)

    var settings = store.active
    settings.renameSpace(space(2), to: "Web")
    #expect(throws: ConfigurationStore.StaleFile.self) { try store.save(settings) }
    #expect(try Data(contentsOf: store.url) == onDisk)
    #expect(store.active == .defaults)

    // Keep My Change: read the file, apply the held change on top, save.
    store.accept(try store.read())
    var merged = store.active
    merged.renameSpace(space(2), to: "Web")
    try store.save(merged)
    let saved = try Configuration.parse(Data(contentsOf: store.url))
    #expect(saved.spaces.map(\.name) == ["Mail", "Web", "Space 3", "Space 4"])
  }

  @Test func unchangedFileIsNotStale() throws {
    var store = ConfigurationStore(url: tempURL())
    try store.load()
    try Data(contentsOf: store.url).write(to: store.url, options: .atomic)
    #expect(try store.read().configuration == store.active)
    var next = store.active
    next.addSpace()
    try store.save(next)
    #expect(store.active == next)
  }

  @Test func parseErrorOnReloadKeepsActiveAndFile() throws {
    var store = ConfigurationStore(url: tempURL())
    try store.load()
    let bad = Data(
      #"{"version": 1, "spaces": [{"id": 1, "name": "A"}, {"id": 1, "name": "B"}]}"#.utf8)
    try bad.write(to: store.url)
    #expect(throws: ConfigurationError.self) { try store.read() }
    #expect(store.active == .defaults)
    #expect(throws: ConfigurationError.self) { try store.save(.defaults) }
    #expect(try Data(contentsOf: store.url) == bad)
  }

  @Test func reconcileFollowsSpacesByIDWithoutReadoption() {
    var model = SpaceModel(configuration: .defaults)
    model.adopt(window(1), into: space(1))
    model.adopt(window(2), into: space(2))
    model.focus(window(2))
    var config = Configuration.defaults
    config.renameSpace(space(2), to: "Web")
    config.moveSpace(space(2), to: 0)
    let added = config.addSpace(named: "New")

    #expect(model.reconcile(with: config).isEmpty)
    #expect(model.spaceOrder == config.spaceOrder)
    #expect(model.space(space(2))?.name == "Web")
    #expect(model.space(space(2))?.windows == [window(2)])
    #expect(model.space(added)?.windows == [])
    #expect(model.focusedSpace == space(2))
    // An unchanged configuration changes nothing.
    let before = model
    model.reconcile(with: config)
    #expect(model == before)
    // Later Spaces never reuse an ID the configuration handed out.
    #expect(model.addSpace(named: "Next").rawValue > added.rawValue)
  }

  @Test func reconcileRemovalKeepsEveryWindowInASpace() throws {
    var model = SpaceModel(configuration: .defaults)
    model.adopt(window(1), into: space(1))
    model.adopt(window(3), into: space(3))
    var config = Configuration.defaults
    try config.removeSpace(space(3), into: space(1))
    try config.removeSpace(space(4), into: space(1))

    // From Settings: the destination comes along. The empty Space just goes.
    var withDestination = model
    #expect(
      withDestination.reconcile(with: config, destinations: [space(3): space(1)])
        == [space(3): space(1), space(4): space(1)])
    #expect(withDestination.spaceOrder == [space(1), space(2)])
    #expect(withDestination.space(space(1))?.windows == [window(1), window(3)])

    // From a file: no destination, so the populated Space stays and its window keeps it.
    #expect(model.reconcile(with: config) == [space(4): space(1)])
    #expect(model.spaceOrder == [space(1), space(2), space(3)])
    #expect(model.spaceID(containing: window(3)) == space(3))
  }

  @Test func reloadThatDropsAnOccupiedSpaceIsStranded() throws {
    var state = RecoveryState()
    state.spaces = [
      .init(id: 1, windows: [key(1)]), .init(id: 3, windows: [key(3)]), .init(id: 4, windows: []),
    ]
    var next = Configuration.defaults
    try next.removeSpace(space(3), into: space(1))
    try next.removeSpace(space(4), into: space(1))
    #expect(state.stranded(from: .defaults, to: next).map(\.id) == [3])
    #expect(state.stranded(from: .defaults, to: .defaults).isEmpty)
  }

  @Test func removedSpaceRecoveryWindowsFollowTheDestination() throws {
    var state = RecoveryState()
    state.spaces = [.init(id: 1, windows: [key(1)]), .init(id: 3, windows: [key(3)])]
    state.shown = 3
    let store = RecoveryStore(url: tempURL().deletingLastPathComponent().appending(path: "r.json"))
    try store.save(state)
    try store.moveSpaces([space(3): space(1)])
    let moved = try store.load()
    #expect(moved.spaces.map(\.id) == [1])
    #expect(moved.spaces[0].windows == [key(1), key(3)])
    #expect(moved.shown == 1)

    // Running: an unmatched window of the removed Space comes back in its destination.
    var recovery = Recovery(state)
    var model = SpaceModel(configuration: .defaults)
    let removed = model.removeSpace(space(3), into: space(1))
    #expect(removed)
    recovery.moveSpace(space(3), into: space(1))
    #expect(recovery.place(window(1), key: key(1), in: &model))
    #expect(recovery.place(window(3), key: key(3), in: &model))
    #expect(model.space(space(1))?.windows == [window(1), window(3)])
    #expect(recovery.leftover.spaces.map(\.id) == [1])
  }

  @Test func heldSessionStartsOnlyOnARepairedFileWithItsCustomSpaces() throws {
    let url = tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let recovery = RecoveryStore(url: url.deletingLastPathComponent().appending(path: "r.json"))
    var custom = Configuration.defaults
    custom.nextSpaceID = 9
    let nine = custom.addSpace(named: "Nine")
    var store = ConfigurationStore(url: url)
    try store.load()
    try store.save(custom)
    // Space 9 holds two windows in order; the second is parked off screen.
    var state = RecoveryState()
    state.spaces = [.init(id: 1, windows: [key(5)]), .init(id: 9, windows: [key(2), key(1)])]
    state.shown = 9
    state.hidden = [
      RecoveryRecord(window: key(1), restore: CGRect(x: 0, y: 0, width: 400, height: 300))
    ]
    try recovery.save(state)
    let savedRecovery = try Data(contentsOf: recovery.url)

    try Data("{ not json".utf8).write(to: url)
    var relaunched = ConfigurationStore(url: url)
    guard case .hold = SessionStart.launch(&relaunched, recovery: recovery) else {
      Issue.record("a malformed file started management")
      return
    }
    // Still broken, missing, or valid but without Space 9: held, nothing accepted or written.
    #expect(SessionStart.reload(&relaunched, recovery: recovery) != .manage(state))
    try FileManager.default.removeItem(at: url)
    #expect(SessionStart.reload(&relaunched, recovery: recovery) != .manage(state))
    #expect(!FileManager.default.fileExists(atPath: url.path))
    try Configuration.defaults.encoded().write(to: url)
    guard case .hold(let why) = SessionStart.reload(&relaunched, recovery: recovery) else {
      Issue.record("a file without Space 9 started management")
      return
    }
    #expect(why.contains("id 9"))
    #expect(relaunched.active == .defaults)
    #expect(try Data(contentsOf: recovery.url) == savedRecovery)

    // Repaired: management starts with Space 9 and its order.
    try custom.encoded().write(to: url)
    #expect(SessionStart.reload(&relaunched, recovery: recovery) == .manage(state))
    #expect(relaunched.active == custom)
    var model = SpaceModel(configuration: relaunched.active)
    var restored = Recovery(state)
    if let shown = restored.shown { model.focusSpace(shown) }
    for n in [1, 2, 5] { #expect(restored.place(window(n), key: key(n), in: &model)) }
    #expect(model.focusedSpace == nine)
    #expect(model.space(nine)?.windows == [window(2), window(1)])
    #expect(restored.takeRecord(for: key(1)) == state.hidden[0])

    // Restart after the repair: an ordinary launch.
    var restarted = ConfigurationStore(url: url)
    #expect(SessionStart.launch(&restarted, recovery: recovery) == .manage(state))
    #expect(restarted.active == custom)
  }
}
