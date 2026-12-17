import Foundation
import Testing

@testable import BallastCore

/// Sanitized configurations in the shapes shipped Ballast versions wrote or users hand-edited:
/// reordered Spaces with retired IDs, setups for displays that are not connected, rebound and
/// unbound keys, app rules and gap, bar, border and per-layout preferences.
private let fixtures = ["legacy-unversioned", "format-1-v0.2.0"]

private func fixture(_ name: String) throws -> Data {
  let url = try #require(
    Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
  return try Data(contentsOf: url)
}

private func object(_ data: Data) throws -> [String: Any] {
  try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func join(_ path: String, _ key: String) -> String { path.isEmpty ? key : "\(path).\(key)" }

/// Every path where `a` and `b` differ. Arrays compare by position, so reordering is a change.
private func changedPaths(_ a: Any?, _ b: Any?, at path: String = "") -> Set<String> {
  switch (a, b) {
  case (nil, nil):
    return []
  case (let a as [String: Any], let b as [String: Any]):
    return Set(a.keys).union(b.keys).reduce(into: []) {
      $0.formUnion(changedPaths(a[$1], b[$1], at: join(path, $1)))
    }
  case (let a as [Any], let b as [Any]) where a.count == b.count:
    return a.indices.reduce(into: []) {
      $0.formUnion(changedPaths(a[$1], b[$1], at: "\(path)[\($1)]"))
    }
  default:
    return (a as? NSObject)?.isEqual(b) == true ? [] : [path]
  }
}

/// Paths of values `file` holds that `actual` does not hold the same way.
private func lost(_ file: Any, in actual: Any?, at path: String = "") -> Set<String> {
  switch file {
  case let file as [String: Any]:
    guard let actual = actual as? [String: Any] else { return [path] }
    return file.reduce(into: []) {
      $0.formUnion(lost($1.value, in: actual[$1.key], at: join(path, $1.key)))
    }
  default:
    return changedPaths(file, actual, at: path)
  }
}

/// Paths `file` leaves out where `actual` does not hold the default.
private func notDefaulted(
  _ file: [String: Any], _ actual: [String: Any], _ defaults: [String: Any], at path: String = ""
) -> Set<String> {
  defaults.reduce(into: []) { out, entry in
    let p = join(path, entry.key)
    switch (file[entry.key], actual[entry.key], entry.value) {
    case (let f as [String: Any], let a as [String: Any], let d as [String: Any]):
      out.formUnion(notDefaulted(f, a, d, at: p))
    case (nil, let a, let d):
      out.formUnion(changedPaths(a, d, at: p))
    default:
      break
    }
  }
}

private struct Folder {
  let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID().uuidString)")
  var config: URL { dir.appending(path: "config.json") }
  var recovery: RecoveryStore { RecoveryStore(url: dir.appending(path: "recovery.json")) }
  var backups: URL { dir.appending(path: "backups") }

  init() throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  func backupNames() -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []
  }

  func remove() { try? FileManager.default.removeItem(at: dir) }
}

/// Launches on `name` as a user upgrading would, checking the upgrade wrote only what it must.
private func launch(_ name: String, in f: Folder) throws -> (ConfigurationStore, Data) {
  let original = try fixture(name)
  try original.write(to: f.config)
  var store = ConfigurationStore(url: f.config)
  #expect(SessionStart.launch(&store, recovery: f.recovery) == .manage(RecoveryState()))
  if try object(original)["version"] == nil {
    let migration = try #require(store.migration)
    #expect(try Data(contentsOf: migration.backup) == original)
    #expect(f.backupNames() == [migration.backup.lastPathComponent])
    let upgraded = try Data(contentsOf: f.config)
    #expect(try Configuration.decode(upgraded).declaredVersion == Configuration.currentVersion)
  } else {
    // A current file is never rewritten just to fill in newer defaults.
    #expect(store.migration == nil)
    #expect(try Data(contentsOf: f.config) == original)
    #expect(f.backupNames().isEmpty)
  }
  return (store, original)
}

private let builtInPanel = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982))
private let rightMonitor = DisplayDescriptor(
  id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1512, y: 0, width: 2560, height: 1440))
private let leftMonitor = DisplayDescriptor(
  id: 21, isBuiltIn: false, frame: DisplayFrame(x: -2560, y: 0, width: 2560, height: 1440))

/// Undock, dock, desk, two externals, laptop with two externals, and back to the laptop.
private let dockSequence: [(DisplaySetup, [DisplayDescriptor], [ScreenRole: UInt32])] = [
  (.init(hasBuiltIn: true, externalCount: 0), [builtInPanel], [.builtIn: 1]),
  (
    .init(hasBuiltIn: true, externalCount: 1), [rightMonitor, builtInPanel],
    [.builtIn: 1, .external(1): 20]
  ),
  (.init(hasBuiltIn: false, externalCount: 1), [rightMonitor], [.external(1): 20]),
  (
    .init(hasBuiltIn: false, externalCount: 2), [rightMonitor, leftMonitor],
    [.external(1): 21, .external(2): 20]
  ),
  (
    .init(hasBuiltIn: true, externalCount: 2), [builtInPanel, leftMonitor, rightMonitor],
    [.builtIn: 1, .external(1): 21, .external(2): 20]
  ),
  (.init(hasBuiltIn: true, externalCount: 0), [builtInPanel], [.builtIn: 1]),
]

@Suite struct ConfigurationUpgradeFixtureTests {
  @Test(arguments: fixtures)
  func upgradeKeepsEveryChoiceAndFillsOnlyWhatTheFileLeavesOut(_ name: String) throws {
    let f = try Folder()
    defer { f.remove() }
    let (store, original) = try launch(name, in: f)
    let file = try object(original)
    let loaded = store.active
    let encoded = try object(loaded.encoded())

    #expect(lost(file, in: encoded).isEmpty)
    let defaults = Configuration(
      spaces: loaded.spaces, setups: loaded.setups, shortcuts: loaded.shortcuts,
      appRules: loaded.appRules)
    #expect(notDefaulted(file, encoded, try object(defaults.encoded())).isEmpty)

    // Unbound keys stay unbound: no default binding is added back.
    let actions = try #require(file["shortcuts"] as? [[String: Any]]).compactMap {
      $0["action"] as? String
    }
    #expect(loaded.shortcuts.map(\.action) == actions)
    #expect(
      !Set(ShortcutAction.defaults(spaces: loaded.spaces).map(\.action)).isSubset(of: actions))

    // The comparison is not vacuous: a changed choice is reported.
    var changed = loaded
    changed.innerGap += 1
    #expect(lost(file, in: try object(changed.encoded())) == ["innerGap"])
  }

  @Test(arguments: fixtures)
  func settingsEditsChangeOnlyWhatTheyTouchAndSurviveASecondLoad(_ name: String) throws {
    let f = try Folder()
    defer { f.remove() }
    var (store, _) = try launch(name, in: f)
    let loaded = store.active
    let backups = f.backupNames()

    // The edits Settings makes, through the same calls.
    let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
    let space = loaded.spaceOrder[1]
    let rebound = loaded.shortcuts[0].action
    let unbound = try #require(loaded.shortcuts.last).action
    var edited = loaded
    try edited.renameSpace(space, to: "Deep Work")
    edited.setInnerGap(20)
    edited.layouts.scrollingWidth = 70
    try edited.assign(\.layout, LayoutName.monocle, to: space, in: docked)
    edited.setRule(.init(bundleID: "com.example.new", space: space.rawValue, policy: .float))
    edited.shortcuts[0].keys = "ctrl+opt+shift+cmd+9"
    edited.shortcuts.removeAll { $0.action == unbound }
    try store.save(edited)
    #expect(store.active == edited)

    let setupIndex = try #require(loaded.setups.firstIndex { $0.setup == docked })
    let placementIndex = try #require(
      loaded.setups[setupIndex].spaces.firstIndex { $0.space == space.rawValue })
    #expect(
      changedPaths(try object(loaded.encoded()), try object(edited.encoded()))
        == [
          "spaces[1].name", "innerGap", "layouts.scrollingWidth",
          "setups[\(setupIndex)].spaces[\(placementIndex)].layout", "appRules", "shortcuts",
        ])
    #expect(edited.appRules.dropLast() == loaded.appRules[...])
    #expect(
      edited.shortcuts
        == [.init(action: rebound, keys: "ctrl+opt+shift+cmd+9")]
        + loaded.shortcuts.dropFirst().dropLast())

    // Second load: a relaunch and Reload Config read back exactly the edited configuration
    // and write nothing, not even another backup.
    let saved = try Data(contentsOf: f.config)
    var again = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&again, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(again.active == edited)
    #expect(again.migration == nil)
    try again.accept(try again.read())
    #expect(again.active == edited)
    #expect(try Data(contentsOf: f.config) == saved)
    #expect(f.backupNames() == backups)
  }

  @Test(arguments: fixtures)
  func dockChangesKeepSpaceIDsMembershipOrderAndSavedAssignments(_ name: String) throws {
    let f = try Folder()
    defer { f.remove() }
    let (store, original) = try launch(name, in: f)
    let file = try object(original)
    let ids = try #require(file["spaces"] as? [[String: Any]]).map {
      SpaceID(rawValue: try #require($0["id"] as? UInt64))
    }

    var model = SpaceModel(configuration: store.active)
    #expect(model.spaceOrder == ids)
    for (i, id) in ids.enumerated() {
      model.adopt(WindowID(pid: 100 + Int32(i), number: 1), into: id)
      model.adopt(WindowID(pid: 100 + Int32(i), number: 2), into: id, floating: i == 1)
    }
    model.focus(WindowID(pid: 100, number: 2))

    // A second load, then Reload Config reconciles the running model: nothing moves.
    var again = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&again, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(again.active == store.active)
    let before = model
    #expect(model.reconcile(with: again.active).isEmpty)
    #expect(model == before)

    // The user's placements per setup, read straight from the fixture.
    var placements: [DisplaySetup: [SpaceID: ResolvedSpace]] = [:]
    for setup in try #require(file["setups"] as? [[String: Any]]) {
      let key = DisplaySetup(
        hasBuiltIn: try #require(setup["builtIn"] as? Bool),
        externalCount: try #require(setup["externals"] as? Int))
      for p in try #require(setup["spaces"] as? [[String: Any]]) {
        let display = try #require(p["display"] as? String)
        placements[key, default: [:]][SpaceID(rawValue: try #require(p["space"] as? UInt64))] =
          ResolvedSpace(
            role: try #require(ScreenRole(configName: display)),
            layout: LayoutName(try #require(p["layout"] as? String)), isFallback: false)
      }
    }

    var tracker = SetupTracker()
    for (setup, snapshot, displays) in dockSequence {
      let changed = tracker.displaysChanged(snapshot, model: model, saved: again.active.mappings)
      #expect(changed)
      let arrangement = try #require(tracker.current)
      #expect(arrangement.placement.setup == setup)
      #expect(Set(arrangement.resolution.spaces.keys) == Set(ids))
      for (id, saved) in placements[setup] ?? [:] {
        #expect(arrangement.resolution.spaces[id] == saved, "\(setup.key) \(id)")
        #expect(arrangement.display(of: id) == displays[saved.role], "\(setup.key) \(id)")
      }
    }
    #expect(model.spaceOrder == ids)
  }
}
