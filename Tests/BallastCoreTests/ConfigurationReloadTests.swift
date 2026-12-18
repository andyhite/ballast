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
private let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
private let laptop = DisplaySetup(hasBuiltIn: true, externalCount: 0)

@Suite struct ConfigurationReloadTests {
  @Test func externalEditHoldsSettingsSaveUntilReadAgain() throws {
    var store = ConfigurationStore(url: tempURL())
    try store.load()
    var external = Configuration.defaults
    try external.renameSpace(space(1), to: "Mail")
    // An editor that replaces the file: a new file renamed over the old one.
    try external.encoded().write(to: store.url, options: .atomic)
    let onDisk = try Data(contentsOf: store.url)

    var settings = store.active
    try settings.renameSpace(space(2), to: "Web")
    #expect(throws: ConfigurationStore.StaleFile.self) { try store.save(settings) }
    #expect(try Data(contentsOf: store.url) == onDisk)
    #expect(store.active == .defaults)

    // Keep My Change: read the file, apply the held change on top, save.
    try store.accept(try store.read())
    var merged = store.active
    try merged.renameSpace(space(2), to: "Web")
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
    try next.addSpace()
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

  @Test func reconcileFollowsSpacesByIDWithoutReadoption() throws {
    var model = SpaceModel(configuration: .defaults)
    model.adopt(window(1), into: space(1))
    model.adopt(window(2), into: space(2))
    model.focus(window(2))
    var config = Configuration.defaults
    try config.renameSpace(space(2), to: "Web")
    config.moveSpace(space(2), to: 0)
    let added = try config.addSpace(named: "New")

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
    #expect(try model.addSpace(named: "Next").rawValue > added.rawValue)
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
    var store = ConfigurationStore(url: tempURL())
    defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
    try store.load()
    #expect(state.stranded(by: try store.read(), running: .defaults) == nil)
    try next.encoded().write(to: store.url, options: .atomic)
    let file = try store.read()
    let stranded = state.stranded(by: file, running: .defaults)
    #expect(stranded?.spaces.map(\.id) == [3])
    #expect(stranded?.file.configuration.spaceOrder == [space(1), space(2)])
    #expect(state.stranded(by: file, running: .defaults, resolved: [space(3): space(1)]) == nil)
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
    var next = Configuration.defaults
    try next.removeSpace(space(3), into: space(1))
    recovery.reconcile(
      &model, with: next, destinations: [space(3): space(1)], key: { key($0.number) })
    #expect(model.space(space(3)) == nil)
    #expect(recovery.shown == space(1))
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
    let nine = try custom.addSpace(named: "Nine")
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
    // Still broken, missing, or valid but without Space 9: held, nothing written.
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
    #expect(restored.leftover.hidden.first == state.hidden[0])

    // Restart after the repair: an ordinary launch.
    var restarted = ConfigurationStore(url: url)
    #expect(SessionStart.launch(&restarted, recovery: recovery) == .manage(state))
    #expect(restarted.active == custom)
  }

  /// Space 9 held windows 2 and 1 in that order when Ballast quit; config.json then lost
  /// Space 9 and every reference to it behind Ballast's back and stayed valid.
  @Test func coldLaunchHoldsAValidFileMissingAnOccupiedSpaceUntilRepaired() throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var custom = Configuration.defaults
    custom.nextSpaceID = 9
    let nine = try custom.addSpace(named: "Nine")
    var state = RecoveryState()
    state.spaces = [
      .init(id: 1, windows: [key(5)], tiled: [key(5)]),
      .init(id: 9, windows: [key(2), key(1)], floating: [key(1)], tiled: [key(2)]),
    ]
    state.shown = 9
    state.hidden = [
      RecoveryRecord(window: key(1), restore: CGRect(x: 0, y: 0, width: 400, height: 300))
    ]
    try recovery.save(state)
    let savedRecovery = try Data(contentsOf: recovery.url)
    try Configuration.defaults.encoded().write(to: url)
    let edited = try Data(contentsOf: url)
    let running: (Int32) -> Double? = { _ in 1 }

    // Both still open, only one, or a window list that cannot be read: each holds launch, and
    // observation start (permission granted or given back), before anything is adopted or
    // written.
    for alive: Set<WindowID>? in [
      [window(1), window(2), window(5)], [window(1)], nil,
    ] {
      var store = ConfigurationStore(url: url)
      guard
        case .hold(let why) = SessionStart.launch(
          &store, recovery: recovery, started: running, alive: alive)
      else {
        Issue.record("launch managed with \(String(describing: alive))")
        continue
      }
      #expect(why.contains("id 9") && why.contains("Reload Config"))
      guard
        case .hold = SessionStart.resume(
          recovery, config: store.active, started: running, alive: alive)
      else {
        Issue.record("observation started with \(String(describing: alive))")
        continue
      }
    }
    #expect(try Data(contentsOf: url) == edited)
    #expect(try Data(contentsOf: recovery.url) == savedRecovery)
    // Emergency restore while held shows the hidden window and keeps Space 9's order.
    var held = state
    let client = ScriptedClient([window(1): CGRect(x: 5000, y: 5000, width: 400, height: 300)])
    let cocoa = CGRect(x: 0, y: -800, width: 1000, height: 800)
    let screen = ScreenArea(id: 1, frame: cocoa, visible: cocoa, primaryHeight: 0)
    #expect(held.restoreHidden(screens: [screen], started: running, client: client) == [key(1)])
    #expect(client.frames[window(1)] == state.hidden[0].restore)
    #expect(held.spaces == state.spaces)

    // Space 9's windows confirmed closed (process gone or pid reused): nothing is orphaned.
    let closed: [((Int32) -> Double?, Set<WindowID>)] = [
      (running, [window(5)]), ({ _ in 2 }, [window(1), window(2)]),
    ]
    for (started, alive) in closed {
      var store = ConfigurationStore(url: url)
      guard
        case .manage(let left) = SessionStart.launch(
          &store, recovery: recovery, started: started, alive: alive)
      else {
        Issue.record("closed windows held launch")
        continue
      }
      #expect(!left.spaces.contains { $0.id == 9 && !$0.windows.isEmpty })
      #expect(left.hidden.isEmpty)
    }

    // Repaired: Space 9 comes back with its order and float.
    var relaunched = ConfigurationStore(url: url)
    _ = SessionStart.launch(&relaunched, recovery: recovery, started: running, alive: nil)
    try custom.encoded().write(to: url)
    let alive: Set<WindowID> = [window(1), window(2), window(5)]
    #expect(
      SessionStart.reload(&relaunched, recovery: recovery, started: running, alive: alive)
        == .manage(state))
    #expect(relaunched.active == custom)
    var model = SpaceModel(configuration: relaunched.active)
    var restored = Recovery(state)
    for n in [1, 2, 5] {
      let back = restored.adopt(
        window(n), key: key(n), as: .place(space: nil, floating: false), in: &model)
      #expect(back)
    }
    #expect(model.space(nine)?.windows == [window(2), window(1)])
    #expect(model.space(nine)?.floating == [window(1)])
    // And the next launch, or a permission regrant, is ordinary.
    var restarted = ConfigurationStore(url: url)
    #expect(
      SessionStart.launch(&restarted, recovery: recovery, started: running, alive: alive)
        == .manage(state))
    #expect(
      SessionStart.resume(recovery, config: custom, started: running, alive: alive)
        == .manage(state))
  }

  @Test(arguments: [1.0, nil])
  func missingFileNextToALiveSessionIsNotAFirstRun(start: Double?) throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    let running: (Int32) -> Double? = { _ in start }

    // A new install: no files at all. The defaults are written and managed.
    var fresh = ConfigurationStore(url: url)
    #expect(
      SessionStart.launch(&fresh, recovery: recovery, started: running, alive: [])
        == .manage(RecoveryState()))
    #expect(FileManager.default.fileExists(atPath: url.path) && fresh.active == .defaults)
    try FileManager.default.removeItem(at: url)

    // config.json gone while the last session still has windows: held, nothing written.
    var state = RecoveryState()
    state.spaces = [.init(id: 2, windows: [key(1)])]
    try recovery.save(state)
    for alive: Set<WindowID>? in [[window(1)], nil] {
      var store = ConfigurationStore(url: url)
      guard
        case .hold(let why) = SessionStart.launch(
          &store, recovery: recovery, started: running, alive: alive)
      else {
        Issue.record("a missing file next to a session started management")
        continue
      }
      #expect(why.contains("missing") && why.contains("Reload Config"))
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    // Putting the file back repairs it.
    var store = ConfigurationStore(url: url)
    _ = SessionStart.launch(&store, recovery: recovery, started: running, alive: [window(1)])
    try Configuration.defaults.encoded().write(to: url)
    #expect(
      SessionStart.reload(&store, recovery: recovery, started: running, alive: [window(1)])
        == .manage(state))
    try FileManager.default.removeItem(at: url)

    // Every saved window verifiably closed: nothing survives, so it is a first run again.
    var after = ConfigurationStore(url: url)
    guard
      case .manage = SessionStart.launch(&after, recovery: recovery, started: running, alive: [])
    else {
      Issue.record("a session whose windows all closed held a first run")
      return
    }
    #expect(FileManager.default.fileExists(atPath: url.path))
  }

  /// Held reload makes the same decision as launch; a first run that could not write retries.
  @Test func firstRunWriteFailureHoldsUntilHeldReloadCanWrite() throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
      try? FileManager.default.removeItem(at: dir)
    }
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    var store = ConfigurationStore(url: url)
    guard case .hold(let reason) = SessionStart.launch(&store, recovery: recovery) else {
      Issue.record("an unwritable first run started management")
      return
    }
    #expect(reason.contains("Reload Config"))
    #expect(!FileManager.default.fileExists(atPath: recovery.url.path))
    #expect(!FileManager.default.fileExists(atPath: url.path))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    #expect(SessionStart.reload(&store, recovery: recovery) == .manage(RecoveryState()))
    #expect(try Data(contentsOf: url) == Configuration.defaults.encoded())
    #expect(store.active == .defaults)
  }

  @Test func missingFileWithUnreadableRecoveryWritesDefaultsOnlyAfterItMovesAside() throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("{ not json".utf8).write(to: recovery.url)
    var store = ConfigurationStore(url: url)
    guard case .hold = SessionStart.launch(&store, recovery: recovery) else {
      Issue.record("an unreadable recovery file started management")
      return
    }
    guard case .hold = SessionStart.reload(&store, recovery: recovery) else {
      Issue.record("a held reload started management")
      return
    }
    #expect(!FileManager.default.fileExists(atPath: url.path))
    try FileManager.default.moveItem(at: recovery.url, to: dir.appending(path: "aside.json"))
    #expect(SessionStart.reload(&store, recovery: recovery) == .manage(RecoveryState()))
    #expect(try Data(contentsOf: url) == Configuration.defaults.encoded())
  }

  private func olderFile(named name: String) -> Data {
    Data(
      """
      {"spaces": [{"id": 7, "name": "\(name)"}], "setups": [],
       "shortcuts": [{"action": "focus-space-7", "keys": "ctrl+7"}],
       "appRules": [{"bundleID": "com.apple.mail", "space": 7, "policy": "float"}]}
      """.utf8)
  }

  @Test func unreadableRecoveryHoldsWithTheValidFileActiveAndUntouched() throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let brokenRecovery = Data("{ not json".utf8)
    try brokenRecovery.write(to: recovery.url)
    let first = olderFile(named: "Mail")
    try first.write(to: url)

    var store = ConfigurationStore(url: url)
    guard case .hold = SessionStart.launch(&store, recovery: recovery) else {
      Issue.record("an unreadable recovery file started management")
      return
    }
    #expect(store.active == (try Configuration.parse(first)))
    #expect(try Data(contentsOf: url) == first)
    #expect(try Data(contentsOf: recovery.url) == brokenRecovery)
    #expect(!FileManager.default.fileExists(atPath: store.backupDirectory.path))
    let second = olderFile(named: "Inbox")
    try second.write(to: url)
    guard case .hold = SessionStart.reload(&store, recovery: recovery) else {
      Issue.record("a held reload started management")
      return
    }
    #expect(store.active == (try Configuration.parse(second)))
    // Neither file is written, upgraded or backed up while held.
    #expect(try Data(contentsOf: url) == second)
    #expect(try Data(contentsOf: recovery.url) == brokenRecovery)
    #expect(!FileManager.default.fileExists(atPath: store.backupDirectory.path))

    try FileManager.default.removeItem(at: recovery.url)
    #expect(SessionStart.reload(&store, recovery: recovery) == .manage(RecoveryState()))
    let backup = try #require(store.migration?.backup)
    #expect(try Data(contentsOf: backup) == second)
  }

  @Test func attachedOnlyWindowsInSpaceNineHoldAMissingFile() throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var state = RecoveryState()
    state.spaces = [.init(id: 9, windows: [], attached: [key(1)])]
    try recovery.save(state)
    let saved = try Data(contentsOf: recovery.url)
    let alive: Set<WindowID> = [window(1)]

    var store = ConfigurationStore(url: url)
    for start in [
      SessionStart.launch(&store, recovery: recovery, alive: alive),
      SessionStart.reload(&store, recovery: recovery, alive: alive),
    ] {
      guard case .hold(let reason) = start else {
        Issue.record("attached windows did not hold")
        continue
      }
      #expect(reason.contains("Put the file back"))
      #expect(!FileManager.default.fileExists(atPath: url.path))
      #expect(try Data(contentsOf: recovery.url) == saved)
    }
  }

  /// config.json as a hand edit leaves it: Spaces 3 and 4 gone with their references, Space 1
  /// renamed, nothing else.
  private func externalEdit(dropping ids: [UInt64], in config: Configuration) -> Configuration {
    var edited = config
    edited.spaces.removeAll { ids.contains($0.id) }
    edited.appRules.removeAll { $0.space.map(ids.contains) ?? false }
    edited.shortcuts.removeAll { $0.space.map(ids.contains) ?? false }
    for i in edited.setups.indices { edited.setups[i].spaces.removeAll { ids.contains($0.space) } }
    if let i = edited.spaces.firstIndex(where: { $0.id == 1 }) { edited.spaces[i].name = "Mail" }
    return edited
  }

  @Test(arguments: [false, true], [nil, 42] as [UInt64?])
  func handRemovalReservesIDsBeforeAddSpace(keep: Bool, floor: UInt64?) throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    var store = ConfigurationStore(url: url)
    try store.load()
    let running = store.active
    var edited = externalEdit(dropping: [4], in: running)
    edited.nextSpaceID = floor
    let bytes = try edited.encoded()
    try bytes.write(to: url, options: .atomic)

    if keep {
      var next = running
      try next.addSpace()
      let stale = #expect(throws: ConfigurationStore.StaleFile.self) { try store.save(next) }
      let edit = ConfigurationStore.HeldEdit(
        change: { try $0.addSpace() }, destinations: [:], file: try #require(stale?.found))
      let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
      _ = try store.keep(edit, over: running, recovery: recovery, moveSaved: false)
    } else {
      try store.accept(try store.read())
      #expect(try Data(contentsOf: url) == bytes)
      var next = store.active
      try next.addSpace()
      try store.save(next)
    }
    #expect(store.active.spaces.map(\.id) == [1, 2, 3, floor ?? 5])
    #expect(try store.read().configuration == store.active)
  }

  @Test func staleRecoveryCannotAuthorizeDroppingLiveOrAttachedWindows() throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    var store = ConfigurationStore(url: url)
    try store.load()
    let running = store.active
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var model = SpaceModel(configuration: running)
    model.adopt(window(1), into: space(1))
    try recovery.save(
      RecoveryState(model: model, shown: space(1), concealer: Concealer()) { key($0.number) })

    // Discovery advanced after the last successful save. The menu omits attached windows.
    model.adopt(window(2), into: space(2))
    model.adoptAttached(window(3), into: space(3))
    var carried = RecoveryState()
    carried.spaces = [.init(id: 4, windows: [key(4)])]
    let live = carried.occupiedSpaces(in: model)
    let bytes = try externalEdit(dropping: [2, 3, 4], in: running).encoded()
    try bytes.write(to: url, options: .atomic)
    let file = try store.read()
    let disk = try recovery.load()
    #expect(disk.stranded(by: file, running: running) == nil)
    let refusal = try #require(disk.stranded(by: file, running: running, live: live))
    #expect(refusal.spaces.map(\.id) == [2, 3, 4])
    let edit = ConfigurationStore.HeldEdit(
      change: { try $0.addSpace() }, destinations: [:], file: bytes)
    #expect(throws: StrandedSpaces.self) {
      try store.keep(edit, over: running, recovery: recovery, moveSaved: false, live: live)
    }
    #expect(store.active == running)
    #expect(try Data(contentsOf: url) == bytes)
    let removal = try refusal.holdRemoval([
      space(2): space(1), space(3): space(1), space(4): space(1),
    ])
    let kept = try store.keep(
      removal, over: running, recovery: recovery, moveSaved: false, live: live)
    model.reconcile(with: kept, destinations: removal.destinations)
    #expect(model.spaceOrder == kept.spaceOrder)
    #expect(model.space(space(1))?.windows == [window(1), window(2)])
    #expect(model.space(space(1))?.attached == [window(3)])
  }

  private struct Files {
    let dir: URL
    var store: ConfigurationStore
    let recovery: RecoveryStore
    let running: Configuration
    let state: RecoveryState

    /// Spaces 1 to 4 hold windows; config.json then drops 3 and 4 behind Ballast's back.
    init() throws {
      let url = tempURL()
      dir = url.deletingLastPathComponent()
      store = ConfigurationStore(url: url)
      try store.load()
      var config = store.active
      config.appRules = [.init(bundleID: "com.apple.mail", space: 3, policy: .tile)]
      config.shortcuts = [.init(action: "focus-space-3", keys: "ctrl+3")]
      try store.save(config)
      running = config
      recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
      var state = RecoveryState()
      state.spaces = [
        .init(id: 1, windows: [key(1)]), .init(id: 2, windows: [key(2)]),
        .init(id: 3, windows: [key(3), key(4)]), .init(id: 4, windows: [key(5)]),
      ]
      state.shown = 3
      try recovery.save(state)
      self.state = state
    }

    var disk: Data { get throws { try Data(contentsOf: store.url) } }
    var saved: RecoveryState { get throws { try recovery.load() } }

    /// Settings removes the Spaces from the running configuration; the save is held because
    /// the file changed, exactly as `Controller.write` holds it.
    mutating func removeInSettings(_ destinations: [SpaceID: SpaceID]) throws
      -> ConfigurationStore.HeldEdit
    {
      let change: (inout Configuration) throws -> Void = { try $0.removeSpaces(destinations) }
      var next = running
      try change(&next)
      do {
        try store.save(next, moving: destinations, in: recovery)
      } catch let stale as ConfigurationStore.StaleFile {
        return .init(change: change, destinations: destinations, file: stale.found)
      }
      Issue.record("a save over an edited file was not held")
      throw CancellationError()
    }
  }

  @Test(arguments: [false, true])
  func keepEditsOnlyTheSelectedRuleFieldUnlessTheRuleWasDeleted(deleted: Bool) throws {
    var files = try Files()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    let id = files.running.appRules[0].id
    var external = files.running
    if deleted {
      external.appRules.removeAll()
    } else {
      external.appRules[0].policy = .float
    }
    let bytes = try external.encoded()
    try bytes.write(to: files.store.url, options: .atomic)
    let change: (inout Configuration) throws -> Void = { try $0.editRule(id, .space(2)) }
    var next = files.running
    try change(&next)
    let stale = #expect(throws: ConfigurationStore.StaleFile.self) { try files.store.save(next) }
    let held = ConfigurationStore.HeldEdit(
      change: change, destinations: [:], file: try #require(stale?.found))
    if deleted {
      let error = #expect(throws: ConfigurationError.self) {
        try files.store.keep(held, over: files.running, recovery: files.recovery, moveSaved: true)
      }
      #expect(error?.description.contains("no longer exists") == true)
      #expect(try files.disk == bytes)
      #expect(files.store.active == files.running)
    } else {
      _ = try files.store.keep(held, over: files.running, recovery: files.recovery, moveSaved: true)
      external.appRules[0].space = 2
      #expect(try Configuration.parse(files.disk) == external)
    }
    #expect(try files.saved == files.state)
  }

  enum InstallTiming: CaseIterable { case beforeQuit, duringRestore, duringAlert, afterCancel }

  @Test(arguments: InstallTiming.allCases)
  func cancelledQuitKeepsInstallAvailableAfterRecoveryRepair(timing: InstallTiming) throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try Data("{".utf8).write(to: recovery.url)
    var store = ConfigurationStore(url: url)
    guard case .hold(let reason) = SessionStart.launch(&store, recovery: recovery) else {
      Issue.record("Expected unreadable recovery to hold launch")
      return
    }

    var session = ManagementLifecycle()
    func send(_ event: ManagementLifecycle.Event) -> ManagementLifecycle.Action {
      session.handle(event, holdReason: reason)
    }
    func checkRecords(_ action: ManagementLifecycle.Action) {
      #expect(action == .checkRecords)
      let result = UpdateRelaunch.unmanaged(
        access: session.gate.isObserving, held: reason, recorded: try? recovery.load())
      #expect(result == .held(reason))
      #expect(send(.updateRestored(result)) == .none)
      #expect(session.update.deferral?.contains(reason) == true)
    }
    #expect(send(.trust(true)) == .none)
    if timing == .beforeQuit { checkRecords(send(.updateRequested)) }
    #expect(session.requestQuit(system: false, trusted: true) == .restore)
    if timing == .duringRestore { #expect(send(.updateRequested) == .none) }
    #expect(throws: RecoveryStore.Unreadable.self) {
      try recovery.restoreRecorded({ _ in [] }, onSaveError: { Issue.record($0) })
    }
    guard case .confirm = session.exit.finish(hidden: nil, mayHaveRecords: true) else {
      Issue.record("Expected a quit confirmation")
      return
    }
    if timing == .duringAlert { #expect(send(.updateRequested) == .none) }
    #expect(send(.trust(true)) == .none)
    _ = session.exit.confirm(quitAnyway: false)
    let refresh = send(.trust(true))
    if timing == .duringRestore || timing == .duringAlert {
      checkRecords(refresh)
    } else {
      #expect(refresh == .none)
    }
    if timing == .afterCancel { checkRecords(send(.updateRequested)) }
    #expect(send(.trust(true)) == .none)

    try recovery.save(RecoveryState())
    #expect(SessionStart.reload(&store, recovery: recovery) == .manage(RecoveryState()))
    #expect(session.handle(.reloaded) == .start)
    #expect(session.handle(.trust(true)) == .none)
    #expect(session.update.deferral != nil)
    #expect(session.handle(.updateRequested) == .restoreActive)
    #expect(session.handle(.updateRestored(.shown)) == .install)
    #expect(session.handle(.trust(true)) == .none)
  }

  @Test(arguments: [false, true])
  func settingsMovesSavedWindowsAfterUpdateStopsObservation(installing: Bool) throws {
    var files = try Files()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    var lifecycle = ManagementLifecycle()
    #expect(lifecycle.handle(.trust(true)) == .start)
    #expect(lifecycle.tracksLive)
    #expect(lifecycle.handle(.updateRequested) == .restoreActive)
    // The worker saved and stopped. Its completion may still be queued on the main thread.
    if installing { #expect(lifecycle.handle(.updateRestored(.shown)) == .install) }

    let destinations = [space(3): space(1)]
    var next = files.running
    try next.removeSpaces(destinations)
    try files.store.save(
      next, moving: destinations, in: lifecycle.tracksLive ? nil : files.recovery)

    let moved = try files.saved
    #expect(moved.spaces.map(\.id) == [1, 2, 4])
    #expect(moved.spaces.first?.windows == [key(1), key(3), key(4)])
    #expect(moved.shown == 1)
    var relaunched = ConfigurationStore(url: files.store.url)
    #expect(SessionStart.launch(&relaunched, recovery: files.recovery) == .manage(moved))
  }

  @Test func settingsResolvesSpacesAFileRemovedThenKeepsItsChange() throws {
    var files = try Files()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    let edited = externalEdit(dropping: [3, 4], in: files.running)
    try edited.encoded().write(to: files.store.url, options: .atomic)
    let onDisk = try files.disk

    // Reload Config refuses: both removed Spaces still hold windows.
    let file = try files.store.read()
    let refused = try #require(files.state.stranded(by: file, running: files.running))
    #expect(refused.spaces.map(\.name) == ["Space 3", "Space 4"])
    let sheet = SpaceRemovalSelection(
      removing: space(3), running: files.running, stranded: refused, picks: [:])
    #expect(sheet.destinations == edited.spaces)
    #expect(sheet.choices.isEmpty)
    #expect(throws: StrandedSpaces.self) { try refused.holdRemoval([space(3): space(1)]) }

    // Removing only one in Settings, then Keep My Change: the other still has no destination,
    // so nothing is applied anywhere.
    let partial = try files.removeInSettings([space(3): space(1)])
    #expect(try files.disk == onDisk)
    #expect(try files.saved == files.state)
    #expect {
      try files.store.keep(partial, over: files.running, recovery: files.recovery, moveSaved: true)
    } throws: { ($0 as? StrandedSpaces)?.spaces.map(\.id) == [4] }
    #expect(try files.disk == onDisk)
    #expect(try files.saved == files.state)
    #expect(files.store.active == files.running)

    // Both, with explicit destinations: the fresh file is kept as edited, once.
    let held = try refused.holdRemoval([space(3): space(1), space(4): space(2)])
    let next = try files.store.keep(
      held, over: files.running, recovery: files.recovery, moveSaved: true)
    var expected = edited
    expected.nextSpaceID = 5
    #expect(next == expected)
    #expect(try Configuration.parse(files.disk) == expected)
    #expect(files.store.active == expected)
    let moved = try files.saved
    #expect(moved.spaces.map(\.id) == [1, 2])
    #expect(moved.spaces[0].windows == [key(1), key(3), key(4)])
    #expect(moved.spaces[1].windows == [key(2), key(5)])
    #expect(moved.shown == 1)

    // A later Space never reuses a removed ID, and a normal Settings edit saves as usual.
    var renamed = files.store.active
    #expect(try renamed.addSpace(named: "New").rawValue == 5)
    try files.store.save(renamed)
    #expect(try Configuration.parse(files.disk).spaces.map(\.name) == ["Mail", "Space 2", "New"])

    // Restart from the two files: an ordinary launch, every window back in order.
    var restarted = ConfigurationStore(url: files.store.url)
    #expect(SessionStart.launch(&restarted, recovery: files.recovery) == .manage(moved))
    var model = SpaceModel(configuration: restarted.active)
    var recovery = Recovery(moved)
    if let shown = recovery.shown { model.focusSpace(shown) }
    for n in 1...5 { #expect(recovery.place(window(n), key: key(n), in: &model)) }
    #expect(model.space(space(1))?.windows == [window(1), window(3), window(4)])
    #expect(model.space(space(2))?.windows == [window(2), window(5)])
    #expect(model.focusedSpace == space(1))
  }

  @Test func keepStopsWithoutPartialApplication() throws {
    var files = try Files()
    defer { try? FileManager.default.removeItem(at: files.dir) }

    // The file also drops the chosen destination.
    try externalEdit(dropping: [2, 3, 4], in: files.running).encoded()
      .write(to: files.store.url, options: .atomic)
    let onDisk = try files.disk
    let held = try files.removeInSettings([space(3): space(2), space(4): space(1)])
    #expect(throws: Configuration.SpaceRemovalError.invalidDestination) {
      try files.store.keep(held, over: files.running, recovery: files.recovery, moveSaved: true)
    }
    #expect(try files.disk == onDisk)
    #expect(try files.saved == files.state)

    // The file changes again after the edit was held: stop, and ask about the new version.
    let edited = externalEdit(dropping: [3, 4], in: files.running)
    try edited.encoded().write(to: files.store.url, options: .atomic)
    let again = try files.removeInSettings([space(3): space(1), space(4): space(1)])
    var newer = edited
    newer.innerGap = 20
    try newer.encoded().write(to: files.store.url, options: .atomic)
    let newest = try files.disk
    #expect {
      try files.store.keep(again, over: files.running, recovery: files.recovery, moveSaved: true)
    } throws: { ($0 as? ConfigurationStore.StaleFile)?.found == newest }
    #expect(try files.disk == newest)
    #expect(try files.saved == files.state)
    #expect(files.store.active == files.running)

    // Cancel (Reload File): the reload is still refused, so the running configuration and the
    // hand edit on disk both stay as they are.
    let reloaded = try files.store.read()
    #expect(files.state.stranded(by: reloaded, running: files.running) != nil)
    #expect(try files.disk == newest)
    #expect(files.store.active == files.running)
  }

  @Test(arguments: [2, 4] as [UInt64])
  func heldRemovalReservesPastSurvivorsAndRemovedSpaces(_ removed: UInt64) throws {
    var files = try Files()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    let incoming = externalEdit(dropping: [removed], in: files.running)
    try incoming.encoded().write(to: files.store.url, options: .atomic)
    let file = try files.store.read()
    let refused = try #require(files.state.stranded(by: file, running: files.running))
    let sheet = SpaceRemovalSelection(
      removing: space(removed), running: files.running, stranded: refused,
      picks: [space(removed): space(1)])
    #expect(sheet.destinations.first?.name == "Mail")
    #expect(sheet.carried != nil)
    let held = try refused.holdRemoval(sheet.choices)
    let kept = try files.store.keep(
      held, over: files.running, recovery: files.recovery, moveSaved: true)
    #expect(kept.spaces == incoming.spaces)
    #expect(kept.appRules == incoming.appRules)
    #expect(kept.shortcuts == incoming.shortcuts)
    var restarted = ConfigurationStore(url: files.store.url)
    let moved = try files.saved
    #expect(moved.spaces.first?.windows == [key(1), key(removed == 2 ? 2 : 5)])
    #expect(SessionStart.launch(&restarted, recovery: files.recovery) == .manage(moved))
    var next = restarted.active
    #expect(try next.addSpace() == space(5))
  }

  @Test(arguments: [false, true])
  func onlyOccupiedSpaceMovesToAnIncomingSpace(moveSaved: Bool) throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    var store = ConfigurationStore(url: url)
    var running = Configuration(spaces: [.init(id: 7, name: "Old")])
    running.nextSpaceID = 42
    try store.save(running)
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var state = RecoveryState()
    state.spaces = [.init(id: 7, windows: [key(2), key(1)], floating: [key(1)])]
    state.shown = 7
    try recovery.save(state)
    let incoming = Configuration(
      spaces: [.init(id: 9, name: "Mail"), .init(id: 10, name: "Code")], innerGap: 17)
    try incoming.encoded().write(to: url, options: .atomic)
    let file = try store.read()
    let refused = try #require(state.stranded(by: file, running: running))
    let empty = SpaceRemovalSelection(
      removing: space(7), running: running, stranded: refused, picks: [:])
    #expect(empty.destinations == incoming.spaces)
    #expect(empty.choices.isEmpty)
    #expect(empty.carried == nil)
    #expect(throws: Configuration.SpaceRemovalError.invalidDestination) {
      try refused.holdRemoval([space(7): space(8)])
    }
    let sheet = SpaceRemovalSelection(
      removing: space(7), running: running, stranded: refused, picks: [space(7): space(10)])
    #expect(sheet.carried != nil)
    let held = try refused.holdRemoval(sheet.choices)
    // Cancel: reloading still refuses the file and neither file has changed.
    let reread = try store.read()
    #expect(state.stranded(by: reread, running: running) == refused)
    #expect(try Data(contentsOf: url) == file.data)
    #expect(try recovery.load() == state)
    #expect(store.active == running)

    let kept = try store.keep(held, over: running, recovery: recovery, moveSaved: moveSaved)
    #expect(kept.spaces == incoming.spaces)
    #expect(kept.innerGap == 17)
    #expect(kept.nextSpaceID == 42)
    if !moveSaved {
      #expect(try recovery.load() == state)
      var model = SpaceModel(configuration: running)
      var pending = Recovery(state)
      #expect(pending.place(window(1), key: key(1), in: &model))
      var standalone = model
      let moved = standalone.reconcile(with: kept, destinations: held.destinations)
      #expect(moved == [space(7): space(10)])
      pending.reconcile(
        &model, with: kept, destinations: held.destinations, key: { key($0.number) })
      #expect(pending.place(window(2), key: key(2), in: &model))
      #expect(model.space(space(10))?.windows == [window(2), window(1)])
      #expect(model.space(space(10))?.floating == [window(1)])
      #expect(model.focusedSpace == space(10))
      try recovery.save(
        RecoveryState(model: model, shown: model.focusedSpace, concealer: Concealer()) {
          key(Int($0.number))
        })
    }
    let saved = try recovery.load()
    let target = try #require(saved.spaces.first { $0.id == 10 })
    #expect(target.windows == [key(2), key(1)])
    #expect(target.floating == [key(1)])
    #expect(saved.shown == 10)
    var restarted = ConfigurationStore(url: url)
    #expect(SessionStart.launch(&restarted, recovery: recovery) == .manage(saved))
    #expect(restarted.active == kept)
  }

  @Test func incomingDestinationChangesBeforeKeep() throws {
    var files = try Files()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    var incoming = Configuration(spaces: [.init(id: 9, name: "New")])
    try incoming.encoded().write(to: files.store.url, options: .atomic)
    let file = try files.store.read()
    let refused = try #require(files.state.stranded(by: file, running: files.running))
    let picks = Dictionary(uniqueKeysWithValues: files.running.spaceOrder.map { ($0, space(9)) })
    let sheet = SpaceRemovalSelection(
      removing: space(2), running: files.running, stranded: refused, picks: picks)
    #expect(sheet.removing == files.running.spaceOrder)
    #expect(sheet.destinations == incoming.spaces)
    let before = try Data(contentsOf: files.recovery.url)
    incoming.spaces = [.init(id: 10, name: "Replacement")]
    try incoming.encoded().write(to: files.store.url, options: .atomic)
    let held = try refused.holdRemoval(sheet.choices)
    let latest = try files.disk
    #expect(throws: ConfigurationStore.StaleFile.self) {
      try files.store.keep(held, over: files.running, recovery: files.recovery, moveSaved: true)
    }
    #expect(try files.disk == latest)
    #expect(try Data(contentsOf: files.recovery.url) == before)
    #expect(files.store.active == files.running)
  }

  @Test func runningSessionMovesLiveFloatingAndUnmatchedWindowsInOrder() throws {
    var files = try Files()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    try externalEdit(dropping: [3, 4], in: files.running).encoded()
      .write(to: files.store.url, options: .atomic)
    let held = try files.removeInSettings([space(3): space(1), space(4): space(1)])
    // A running session saves its own recovery state: the keep leaves it alone.
    let next = try files.store.keep(
      held, over: files.running, recovery: files.recovery, moveSaved: false)
    #expect(try files.saved == files.state)

    // Live: windows 1, 3 (floating) and 5 are matched; 4 is not yet.
    var model = SpaceModel(configuration: files.running)
    var recovery = Recovery(files.state)
    for n in [1, 3, 5] { #expect(recovery.place(window(n), key: key(n), in: &model)) }
    let floated = model.setFloating(window(3), true)
    #expect(floated)
    recovery.reconcile(&model, with: next, destinations: held.destinations, key: { key($0.number) })
    #expect(model.spaceOrder == [space(1), space(2)])
    #expect(model.space(space(1))?.windows == [window(1), window(3), window(5)])
    #expect(model.space(space(1))?.floating == [window(3)])
    #expect(recovery.place(window(4), key: key(4), in: &model))
    #expect(model.space(space(1))?.windows == [window(1), window(3), window(4), window(5)])
  }

  @Test(arguments: [false, true], [false, true])
  func removalAppendsTheWholeSpaceAfterAReorder(late: Bool, newTail: Bool) throws {
    let dir = tempURL().deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    let destination = space(1)
    let source = space(2)
    let moves = [source: destination]
    var next = Configuration.defaults
    try next.removeSpaces(moves)
    let restore = CGRect(x: 40, y: 50, width: 400, height: 300)
    var saved = RecoveryState()
    saved.spaces = [
      .init(id: 1, windows: [key(1), key(2)], tiled: [key(1), key(2)]),
      .init(
        id: 2, windows: [key(3), key(4), key(5)], floating: [key(3)], tiled: [key(4), key(5)]),
    ]
    saved.hidden = [RecoveryRecord(window: key(3), restore: restore)]
    var recovery = Recovery(saved)
    var model = SpaceModel(configuration: .defaults)
    func arrive(_ n: Int) {
      let decision = recovery.listingDecision(for: key(n)) {
        Issue.record("Reapplied a placement rule to saved window \(n)")
        return .attach
      }
      #expect(recovery.adopt(window(n), key: key(n), as: decision, in: &model))
    }
    func checkpoint() throws -> RecoveryState {
      try store.save(
        RecoveryState(
          model: model, shown: destination, concealer: Concealer(), carried: recovery,
          key: { key($0.number) }))
      return try store.load()
    }

    for n in 1...5 where !late || n != 3 { arrive(n) }
    model.reorder(window(2), to: 0)
    if newTail { model.adopt(window(6), into: destination) }
    let expected = newTail ? [2, 1, 6, 3, 4, 5] : [2, 1, 3, 4, 5]
    var stopped = try checkpoint()
    stopped.moveSpaces(moves)
    #expect(stopped.spaces[0].windows == expected.map(key))

    recovery.reconcile(&model, with: next, destinations: moves, key: { key($0.number) })
    let intermediate = try checkpoint()
    #expect(intermediate == stopped)
    #expect(intermediate.spaces.flatMap(\.windows) == expected.map(key))
    #expect(intermediate.spaces[0].floating == [key(3)])
    #expect(intermediate.hidden == saved.hidden)
    #expect(recovery.leftover.spaces.flatMap(\.windows) == (late ? [key(3)] : []))
    if late { arrive(3) }
    #expect(model.space(destination)?.windows == expected.map(window))
    #expect(model.space(destination)?.floating == [window(3)])
    #expect(try checkpoint() == stopped)

    recovery = Recovery(intermediate)
    model = SpaceModel(configuration: next)
    for n in (1...expected.count).reversed() { arrive(n) }
    #expect(model.space(destination)?.windows == expected.map(window))
    #expect(model.space(destination)?.floating == [window(3)])
    #expect(try checkpoint() == stopped)
  }

  @Test func unmatchedTransfersFollowCurrentSpaceOrderAndMovedWindows() throws {
    var saved = RecoveryState()
    saved.spaces = [
      .init(id: 1, windows: [key(1), key(2)]), .init(id: 2, windows: [key(3)]),
      .init(id: 3, windows: [key(4)]), .init(id: 4, windows: [key(5)]),
    ]
    var recovery = Recovery(saved)
    var config = Configuration.defaults
    config.moveSpace(space(3), to: 1)
    var model = SpaceModel(configuration: config)
    for n in [1, 5] { #expect(recovery.place(window(n), key: key(n), in: &model)) }
    model.move(window(5), to: space(1))
    let moves = [space(2): space(1), space(3): space(1)]
    try config.removeSpaces(moves)
    recovery.reconcile(&model, with: config, destinations: moves, key: { key($0.number) })
    let expected = [1, 2, 5, 4, 3]
    let intermediate = RecoveryState(
      model: model, shown: space(1), concealer: Concealer(), carried: recovery,
      key: { key($0.number) })
    #expect(intermediate.spaces.flatMap(\.windows) == expected.map(key))
    for n in [3, 2, 4] { #expect(recovery.place(window(n), key: key(n), in: &model)) }
    #expect(model.space(space(1))?.windows == expected.map(window))
  }

  @Test func recoveryWriteFailureLeavesBothFilesAlone() throws {
    var files = try Files()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    var next = files.running
    try next.removeSpaces([space(3): space(1)])
    let onDisk = try files.disk

    // The recovery state cannot be read: the removal is refused, not half done.
    let blocked = RecoveryStore(url: files.store.url.appending(path: "recovery.json"))
    #expect(throws: RecoveryStore.Unreadable.self) {
      try files.store.save(next, moving: [space(3): space(1)], in: blocked)
    }
    #expect(try files.disk == onDisk)

    // The configuration cannot be written: the moved recovery state is put back.
    let elsewhere = RecoveryStore(
      url: tempURL().deletingLastPathComponent().appending(path: "r.json"))
    defer { try? FileManager.default.removeItem(at: elsewhere.url.deletingLastPathComponent()) }
    try elsewhere.save(files.state)
    let attributes = [FileAttributeKey.posixPermissions: 0o555]
    try FileManager.default.setAttributes(attributes, ofItemAtPath: files.dir.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: files.dir.path)
    }
    #expect(throws: (any Error).self) {
      try files.store.save(next, moving: [space(3): space(1)], in: elsewhere)
    }
    #expect(try files.disk == onDisk)
    #expect(try elsewhere.load() == files.state)
    #expect(files.store.active == files.running)
  }

  /// Code (Space 2) saved as Stack on the builtin display of the docked setup, then shown as
  /// Grid temporarily; Mail (Space 1) shows Track temporarily.
  private struct LayoutFiles {
    let dir: URL
    var store: ConfigurationStore
    let running: Configuration
    var working = WorkingLayouts()
    let code = space(2)
    let mail = space(1)

    init() throws {
      let url = tempURL()
      dir = url.deletingLastPathComponent()
      store = ConfigurationStore(url: url)
      try store.load()
      var config = store.active
      try config.assign(\.layout, .bsp, to: space(1), in: laptop)
      config.assign(.init(role: .builtIn, layout: .stack), to: code, in: docked)
      try store.save(config)
      running = config
      working.sync(setup: docked)
      let resolution = config.resolution(for: docked)
      working.set(.grid, for: code, resolved: resolution.spaces[code]!)
      working.set(.track, for: mail, resolved: resolution.spaces[mail]!)
    }

    var onDisk: Configuration {
      get throws { try Configuration.parse(Data(contentsOf: store.url)) }
    }

    /// Save to This Setup for Code, built and held exactly as `Controller` builds and holds it.
    var layoutSave: WorkingLayouts.LayoutSave {
      get throws {
        try #require(
          working.layoutSave(code, resolution: running.resolution(for: docked), setup: docked))
      }
    }

    /// Runs `change` on the running configuration and saves it, which the edited file holds.
    mutating func hold(_ change: @escaping (inout Configuration) throws -> Void) throws
      -> ConfigurationStore.HeldEdit
    {
      var next = running
      try change(&next)
      do {
        try store.save(next)
      } catch let stale as ConfigurationStore.StaleFile {
        return .init(change: change, destinations: [:], file: stale.found)
      }
      Issue.record("a save over an edited file was not held")
      throw CancellationError()
    }

    /// An external editor replaces config.json with `edit` applied to what is on disk now.
    func externally(_ edit: (inout Configuration) throws -> Void) throws {
      var config = try onDisk
      try edit(&config)
      try config.encoded().write(to: store.url, options: .atomic)
    }

    mutating func keep(_ held: ConfigurationStore.HeldEdit) throws -> Configuration {
      try store.keep(
        held, over: running, recovery: RecoveryStore(url: dir.appending(path: "recovery.json")),
        moveSaved: true)
    }
  }

  @Test func keepReplaysAHeldLayoutSaveOverEveryNewerFile() throws {
    var files = try LayoutFiles()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    let save = try files.layoutSave
    // An unrelated field and a new valid display for Code, by an editor that replaces the file.
    try files.externally {
      $0.innerGap = 20
      try $0.assign(\.role, .external(1), to: files.code, in: docked)
    }
    var held = try files.hold { try save.apply(to: &$0) }
    let first = try Data(contentsOf: files.store.url)

    // The file changes again before Keep My Change: nothing is written, and the same edit is
    // held against the newest file.
    try files.externally { $0.outerGap = 4 }
    let newest = try Data(contentsOf: files.store.url)
    #expect(newest != first)
    do {
      _ = try files.keep(held)
      Issue.record("a keep over a newer file was written")
    } catch let stale as ConfigurationStore.StaleFile {
      #expect(stale.found == newest)
      held = .init(change: held.change, destinations: [:], file: stale.found)
    }
    #expect(try Data(contentsOf: files.store.url) == newest)

    // Code shows Track now; Keep My Change still saves the Grid the user chose to save.
    files.working.set(
      .track, for: files.code,
      resolved: files.running.resolution(for: docked).spaces[
        files.code]!)
    let kept = try files.keep(held)
    let reopened = try files.onDisk
    #expect(reopened == kept)
    #expect(reopened.innerGap == 20)
    #expect(reopened.outerGap == 4)
    let mapping = try #require(reopened.mapping(for: docked))
    #expect(
      mapping.assignments[files.code] == SpaceAssignment(role: .external(1), layout: .grid))
    for other in reopened.spaceOrder where other != files.code {
      #expect(mapping.assignments[other] == files.running.mapping(for: docked)?.assignments[other])
    }
    #expect(reopened.mapping(for: laptop) == files.running.mapping(for: laptop))

    // Only a temporary layout still equal to the saved one would clear: Code's later Track and
    // Mail's Track stay.
    files.working.committed(save)
    let resolution = reopened.resolution(for: docked)
    #expect(
      files.working.layout(of: files.code, resolved: resolution.spaces[files.code]!) == .track)
    #expect(
      files.working.layout(of: files.mail, resolved: resolution.spaces[files.mail]!) == .track)
  }

  @Test func keepCommitsOnlyTheSavedTemporaryLayout() throws {
    var files = try LayoutFiles()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    let save = try files.layoutSave
    try files.externally { $0.innerGap = 20 }
    let held = try files.hold { try save.apply(to: &$0) }
    let kept = try files.keep(held)
    files.working.committed(save)
    let resolution = kept.resolution(for: docked)
    #expect(
      !files.working.hasUnsavedChanges(of: files.code, resolved: resolution.spaces[files.code]!))
    #expect(files.working.layout(of: files.code, resolved: resolution.spaces[files.code]!) == .grid)
    #expect(
      files.working.hasUnsavedChanges(of: files.mail, resolved: resolution.spaces[files.mail]!))
  }

  @Test func aHeldLayoutSaveIsNeverConsumedWithoutAWrite() throws {
    var files = try LayoutFiles()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    let save = try files.layoutSave
    try files.externally { $0.innerGap = 20 }
    let held = try files.hold { try save.apply(to: &$0) }
    let onDisk = try Data(contentsOf: files.store.url)
    let resolved = files.running.resolution(for: docked).spaces[files.code]!

    // Reload File: the file is read as it is; the Grid stays temporary and still saveable.
    try files.store.accept(try files.store.read())
    #expect(try Data(contentsOf: files.store.url) == onDisk)
    #expect(try files.onDisk.mapping(for: docked)?.assignments[files.code]?.layout == .stack)
    #expect(files.working.hasUnsavedChanges(of: files.code, resolved: resolved))
    #expect(try files.layoutSave == save)

    // A failed write: the directory refuses the new file.
    let readOnly: [FileAttributeKey: Any] = [.posixPermissions: 0o555]
    try FileManager.default.setAttributes(readOnly, ofItemAtPath: files.dir.path)
    #expect(throws: (any Error).self) { try files.keep(held) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.dir.path)
    #expect(try Data(contentsOf: files.store.url) == onDisk)

    // The file removes Code: the save names it and writes nothing.
    try files.externally { try $0.removeSpace(space(2), into: space(1)) }
    let removed = try Data(contentsOf: files.store.url)
    let again = ConfigurationStore.HeldEdit(change: held.change, destinations: [:], file: removed)
    #expect(throws: Configuration.AssignmentError.spaceRemoved) { try files.keep(again) }
    #expect(try Data(contentsOf: files.store.url) == removed)
    #expect(files.working.hasUnsavedChanges(of: files.code, resolved: resolved))
  }

  @Test func aHeldPickerEditReplaysOnlyItsField() throws {
    var files = try LayoutFiles()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    let code = files.code
    // The layout picker, as SettingsView builds it, while the file gives Code a new display.
    try files.externally { try $0.assign(\.role, .external(1), to: code, in: docked) }
    let layout = try files.hold { try $0.assign(\.layout, .bsp, to: code, in: docked) }
    _ = try files.keep(layout)
    #expect(
      try files.onDisk.mapping(for: docked)?.assignments[code]
        == SpaceAssignment(role: .external(1), layout: .bsp))

    // The display picker, while the file gives Code a new layout.
    try? FileManager.default.removeItem(at: files.dir)
    files = try LayoutFiles()
    try files.externally { try $0.assign(\.layout, .scrolling, to: code, in: docked) }
    let role = try files.hold { try $0.assign(\.role, .external(1), to: code, in: docked) }
    _ = try files.keep(role)
    #expect(
      try files.onDisk.mapping(for: docked)?.assignments[code]
        == SpaceAssignment(role: .external(1), layout: .scrolling))
  }

  @Test func heldLayoutPickerCannotRestoreAnAssignmentRemovedOnDisk() throws {
    var files = try LayoutFiles()
    defer { try? FileManager.default.removeItem(at: files.dir) }
    let code = files.code
    try files.externally { config in
      var mapping = try #require(config.mapping(for: docked))
      mapping.assignments[code] = nil
      config.setMapping(mapping, for: docked)
    }
    let bytes = try Data(contentsOf: files.store.url)
    let held = try files.hold { try $0.assign(\.layout, .grid, to: code, in: docked) }
    #expect(throws: Configuration.AssignmentError.noDisplay) { try files.keep(held) }
    #expect(try Data(contentsOf: files.store.url) == bytes)
    #expect(files.store.active == files.running)
    try files.store.accept(try files.store.read())
    var next = files.store.active
    #expect(next.resolution(for: docked).spaces[code]?.isFallback == true)
    try next.assign(\.role, .external(1), to: code, in: docked)
    try next.assign(\.layout, .grid, to: code, in: docked)
    try files.store.save(next)
    #expect(
      try files.onDisk.mapping(for: docked)?.assignments[code]
        == SpaceAssignment(role: .external(1), layout: .grid))
  }

  /// Keep My Change for a removal of a near-limit Space the file already dropped: its ID stays
  /// reserved without wrapping, and the next Add Space fails without writing.
  @Test func heldRemovalOfAnAbsentNearLimitIDKeepsItRetired() throws {
    for absent in [UInt64.max - 1, UInt64.max] {
      let url = tempURL()
      let dir = url.deletingLastPathComponent()
      defer { try? FileManager.default.removeItem(at: dir) }
      var store = ConfigurationStore(url: url)
      try store.load()
      var running = store.active
      running.spaces.append(.init(id: absent, name: "Edge"))
      try store.save(running)
      running = store.active
      // Hand edit drops the Space and nextSpaceID: a legacy file.
      let edited = externalEdit(dropping: [absent], in: running)
      #expect(edited.nextSpaceID == nil)
      try edited.encoded().write(to: url, options: .atomic)

      let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
      let destinations = [space(absent): space(1)]
      var state = RecoveryState()
      state.spaces = [.init(id: absent, windows: [key(1)])]
      try recovery.save(state)
      let file = try store.read()
      let refused = try #require(state.stranded(by: file, running: running))
      let held = try refused.holdRemoval(destinations)
      let kept = try store.keep(held, over: running, recovery: recovery, moveSaved: false)
      #expect(kept.nextSpaceID == .max)
      #expect(kept.spaces.map(\.id) == [1, 2, 3, 4])
      #expect(try Configuration.parse(Data(contentsOf: url)) == kept)

      let bytes = try Data(contentsOf: url)
      var next = store.active
      #expect(throws: SpaceIDsExhausted()) { try next.addSpace() }
      #expect(next == store.active)
      #expect(try Data(contentsOf: url) == bytes)
      var model = SpaceModel(configuration: running)
      model.reconcile(with: kept)
      #expect(throws: SpaceIDsExhausted()) { try model.addSpace(named: "X") }
    }
  }
}
