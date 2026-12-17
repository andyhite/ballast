import Foundation
import Testing

@testable import BallastCore

/// A format 1 body with no `version` key, as an unversioned legacy file holds it.
private let legacy = Data(
  """
  {"spaces": [{"id": 3, "name": "Mail"}, {"id": 1, "name": "Code"}],
   "setups": [{"builtIn": true, "externals": 1, "spaces": [
     {"space": 1, "display": "external-1", "layout": "bsp"},
     {"space": 3, "display": "builtin", "layout": "stack"}]}],
   "shortcuts": [{"action": "focus-space-1", "keys": "ctrl+1"}],
   "appRules": [{"bundleID": "com.apple.mail", "space": 3, "policy": "tile"}]}
  """.utf8)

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

  func permissions(_ url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
  }

  func remove() {
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    try? FileManager.default.removeItem(at: dir)
  }
}

@Suite struct ConfigurationMigrationTests {
  @Test func upgradeAndSettingsFollowTheLinkAndDetectTargetEdits() throws {
    let f = try Folder()
    defer { f.remove() }
    let files = FileManager.default
    let target = f.dir.appending(path: "dotfiles/ballast.json")
    try files.createDirectory(
      at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try legacy.write(to: target)
    let link = "dotfiles/ballast.json"
    try files.createSymbolicLink(atPath: f.config.path, withDestinationPath: link)

    var store = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&store, recovery: f.recovery) == .manage(RecoveryState()))
    let backup = try #require(store.migration?.backup)
    #expect(try Data(contentsOf: backup) == legacy)
    #expect(try Configuration.decode(Data(contentsOf: target)).declaredVersion == 1)
    #expect(try files.destinationOfSymbolicLink(atPath: f.config.path) == link)

    var edited = store.active
    edited.innerGap = 17
    try store.save(edited)
    #expect(try Data(contentsOf: target) == edited.encoded())
    #expect(try files.destinationOfSymbolicLink(atPath: f.config.path) == link)

    let external = try Configuration.defaults.encoded()
    try external.write(to: target, options: .atomic)
    let stale = #expect(throws: ConfigurationStore.StaleFile.self) { try store.save(edited) }
    #expect(stale?.found == external)
    #expect(try Data(contentsOf: target) == external)
    #expect(try files.destinationOfSymbolicLink(atPath: f.config.path) == link)
  }

  @Test func danglingLinkIsUnreadableNotAFirstRunOrASaveDestination() throws {
    let f = try Folder()
    defer { f.remove() }
    let files = FileManager.default
    let target = f.dir.appending(path: "missing/config.json")
    try files.createSymbolicLink(at: f.config, withDestinationURL: target)
    var store = ConfigurationStore(url: f.config)
    guard case .hold(let reason) = SessionStart.launch(&store, recovery: f.recovery) else {
      Issue.record("launch treated a dangling link as a first run")
      return
    }
    #expect(reason.contains("cannot read \(f.config.path)"))
    #expect(throws: ConfigurationError.self) { try store.load() }
    let error = #expect(throws: ConfigurationError.self) { try store.save(.defaults) }
    #expect(error?.description.contains(f.config.path) == true)
    #expect(try files.destinationOfSymbolicLink(atPath: f.config.path) == target.path)
    #expect(!files.fileExists(atPath: target.deletingLastPathComponent().path))
    #expect(!files.fileExists(atPath: f.recovery.url.path))
  }

  @Test func repeatedLaunchAndReloadMigrateOnceIntoOnePrivateBackup() throws {
    let f = try Folder()
    defer { f.remove() }
    var state = RecoveryState()
    state.spaces = [.init(id: 3, windows: [WindowKey(pid: 1, started: 1, number: 2)])]
    try f.recovery.save(state)
    let journal = try Data(contentsOf: f.recovery.url)
    try legacy.write(to: f.config)

    var store = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&store, recovery: f.recovery) == .manage(state))
    let migration = try #require(store.migration)
    #expect(migration.from == nil)
    #expect(try Data(contentsOf: migration.backup) == legacy)
    #expect(migration.description.contains(migration.backup.path))
    #expect(migration.description.contains("copy that file over \(f.config.path)"))
    #expect(try f.permissions(f.backups) == 0o700)
    #expect(try f.permissions(migration.backup) == 0o600)
    let upgraded = try Data(contentsOf: f.config)
    #expect(try Configuration.decode(upgraded).declaredVersion == Configuration.currentVersion)
    #expect(try Configuration.parse(upgraded) == Configuration.parse(legacy))
    #expect(store.active == (try Configuration.parse(legacy)))

    // Relaunch, Reload Config and a held Reload Config find a current file and write nothing.
    var again = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&again, recovery: f.recovery) == .manage(state))
    try again.accept(try again.read())
    #expect(SessionStart.reload(&again, recovery: f.recovery) == .manage(state))
    #expect(again.migration == nil)
    #expect(try Data(contentsOf: f.config) == upgraded)
    #expect(f.backupNames() == [migration.backup.lastPathComponent])
    #expect(try Data(contentsOf: f.recovery.url) == journal)

    // Restoring the backup and reloading migrates again into the same backup.
    try legacy.write(to: f.config)
    try again.accept(try again.read())
    #expect(again.migration?.backup == migration.backup)
    #expect(try Data(contentsOf: f.config) == upgraded)
    #expect(f.backupNames() == [migration.backup.lastPathComponent])
  }

  @Test(arguments: [false, true])
  func upgradeCannotReplaceItsOwnBackup(linkToBackup: Bool) throws {
    let f = try Folder()
    defer { f.remove() }
    let files = FileManager.default
    try legacy.write(to: f.config)
    var first = ConfigurationStore(url: f.config)
    try first.load()
    let backup = try #require(first.migration?.backup)
    if linkToBackup {
      try files.removeItem(at: f.config)
      try files.createSymbolicLink(at: f.config, withDestinationURL: backup)
    } else {
      try legacy.write(to: f.config)
      try files.removeItem(at: backup)
      try files.createSymbolicLink(at: backup, withDestinationURL: f.config)
    }

    var store = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&store, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(store.warning?.contains("cannot back up the original") == true)
    #expect(store.migration == nil)
    var edited = store.active
    edited.innerGap = 17
    #expect(throws: ConfigurationError.self) { try store.save(edited) }
    #expect(try Data(contentsOf: f.config) == legacy)
    #expect(try Data(contentsOf: backup) == legacy)
  }

  @Test func occupiedSpaceBlocksLegacyUpgradeBeforeAcceptance() throws {
    let f = try Folder()
    defer { f.remove() }
    let key = WindowKey(pid: 1, started: 1, number: 2)
    var state = RecoveryState()
    state.spaces = [.init(id: 9, windows: [key], floating: [key])]
    state.hidden = [.init(window: key, restore: .zero)]
    try f.recovery.save(state)
    try legacy.write(to: f.config)
    var store = ConfigurationStore(url: f.config)
    let listed: Set<WindowID> = [key.id]
    for start in [
      SessionStart.launch(&store, recovery: f.recovery, alive: listed),
      SessionStart.reload(&store, recovery: f.recovery, alive: listed),
      SessionStart.resume(f.recovery, config: .defaults, alive: listed),
      SessionStart.launch(&store, recovery: f.recovery, started: { _ in 1 }, alive: listed),
    ] {
      guard case .hold(let why) = start else {
        Issue.record("managed an incompatible session")
        continue
      }
      #expect(why.contains("id 9") && why.contains("Reload Config"))
    }
    #expect(store.active == (try Configuration.parse(legacy)))
    #expect(try Data(contentsOf: f.config) == legacy)
    #expect(f.backupNames().isEmpty)
    #expect(try f.recovery.load() == state)

    // A different start proves reuse even when WindowServer cannot answer.
    guard
      case .manage(let pruned) = SessionStart.launch(
        &store, recovery: f.recovery, started: { _ in 2 }, alive: nil)
    else {
      Issue.record("a reused PID blocked migration")
      return
    }
    #expect(!pruned.holdsWindows && pruned.spaces[0].floating.isEmpty)
    #expect(store.active == (try Configuration.parse(legacy)))
    #expect(f.backupNames().count == 1)
  }

  @Test func backupFailureDefersUpgradeUntilSettingsSave() throws {
    let f = try Folder()
    defer { f.remove() }
    var store = ConfigurationStore(url: f.config)
    try store.load()  // First run: current defaults.
    try legacy.write(to: f.config)
    try Data("in the way".utf8).write(to: f.backups)  // The backup folder cannot be made.

    #expect(SessionStart.reload(&store, recovery: f.recovery) == .manage(RecoveryState()))
    // The running session had Space 4 before the hand edit; the unchanged file doesn't.
    var expected = try Configuration.parse(legacy)
    expected.nextSpaceID = 5
    #expect(store.active == expected)
    #expect(store.warning?.contains("cannot back up the original") == true)
    #expect(store.migration == nil)
    #expect(try Data(contentsOf: f.config) == legacy)

    var cold = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&cold, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(cold.active == (try Configuration.parse(legacy)))
    #expect(cold.warning?.contains("not upgraded") == true)
    var edited = cold.active
    edited.innerGap = 17
    #expect(throws: ConfigurationError.self) { try cold.save(edited) }
    #expect(try Data(contentsOf: f.config) == legacy)
    try FileManager.default.removeItem(at: f.backups)
    try cold.save(edited)
    #expect(cold.warning == nil)
    let backup = try #require(cold.migration?.backup)
    #expect(try Data(contentsOf: backup) == legacy)
    #expect(try Data(contentsOf: f.config) == edited.encoded())
  }

  @Test func deferredSettingsUpgradeRequiresTheOriginalUntilReload() throws {
    let f = try Folder()
    defer { f.remove() }
    let files = FileManager.default
    try legacy.write(to: f.config)
    try Data("blocked".utf8).write(to: f.backups)
    var store = ConfigurationStore(url: f.config)
    try store.load()
    try files.removeItem(at: f.backups)
    var edited = store.active
    edited.innerGap = 17

    try files.removeItem(at: f.config)
    #expect(throws: ConfigurationStore.StaleFile.self) { try store.save(edited) }
    #expect(!store.hasFile)
    let external = try Configuration.defaults.encoded()
    try external.write(to: f.config)
    #expect(throws: ConfigurationStore.StaleFile.self) { try store.save(edited) }
    #expect(try Data(contentsOf: f.config) == external)
    #expect(store.active == (try Configuration.parse(legacy)))
    #expect(f.backupNames().isEmpty)

    // Accepting a current file restores the usual Settings behavior for a missing file.
    try store.accept(try store.read())
    try files.removeItem(at: f.config)
    try store.save(edited)
    #expect(try Data(contentsOf: f.config) == edited.encoded())
  }

  @Test func interruptedWriteKeepsTheOriginalAndTheNextLaunchFinishes() throws {
    let f = try Folder()
    defer { f.remove() }
    try legacy.write(to: f.config)
    try FileManager.default.createDirectory(at: f.backups, withIntermediateDirectories: false)
    // The backup is written, then replacing config.json fails.
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.dir.path)

    var store = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&store, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(store.active == (try Configuration.parse(legacy)))
    #expect(store.warning?.contains("config.json was not upgraded:") == true)
    #expect(store.migration == nil)
    #expect(try Data(contentsOf: f.config) == legacy)
    let names = f.backupNames()
    try #require(names.count == 1)
    #expect(try Data(contentsOf: f.backups.appending(path: names[0])) == legacy)

    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.dir.path)
    var next = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&next, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(next.migration?.backup.lastPathComponent == names[0])
    #expect(f.backupNames() == names)
    #expect(try Configuration.decode(Data(contentsOf: f.config)).declaredVersion == 1)
  }

  @Test func reloadRetriesUpgradeOfReadOnlySymlinkTarget() throws {
    let f = try Folder()
    defer { f.remove() }
    let files = FileManager.default
    let dir = f.dir.appending(path: "dotfiles")
    let target = dir.appending(path: "config.json")
    try files.createDirectory(at: dir, withIntermediateDirectories: false)
    try legacy.write(to: target)
    try files.createSymbolicLink(at: f.config, withDestinationURL: target)
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
    var store = ConfigurationStore(url: f.config)
    store.steps = [
      {
        $0["version"] = 1
        $0["innerGap"] = 17
      }
    ]
    #expect(SessionStart.reload(&store, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(store.active.innerGap == 17)
    #expect(store.warning?.contains("not upgraded") == true)
    #expect(try Data(contentsOf: target) == legacy)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    #expect(SessionStart.reload(&store, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(store.warning == nil)
    let backup = try #require(store.migration?.backup)
    #expect(try Data(contentsOf: backup) == legacy)
    #expect(try Configuration.decode(Data(contentsOf: target)).declaredVersion == 1)
  }

  @Test func invalidMigratedResultIsNeverWritten() throws {
    let f = try Folder()
    defer { f.remove() }
    var store = ConfigurationStore(url: f.config)
    try store.load()
    try legacy.write(to: f.config)

    let broken: [[@Sendable (inout [String: Any]) -> Void]] = [
      [
        {
          $0["version"] = 1
          $0["spaces"] = "none"
        }
      ],  // Fails validation.
      [{ _ in }],  // Ends unversioned.
      [{ $0["version"] = 2 }],  // Overshoots the current format.
    ]
    for steps in broken {
      store.steps = steps
      #expect(throws: ConfigurationError.self) { try store.accept(try store.read()) }
      guard case .hold = SessionStart.launch(&store, recovery: f.recovery) else {
        Issue.record("managed an invalid migration")
        return
      }
      #expect(store.active == .defaults)
      #expect(try Data(contentsOf: f.config) == legacy)
      #expect(f.backupNames().isEmpty)
    }
  }

  @Test func fileChangedOnDiskDuringMigrationIsKept() throws {
    let f = try Folder()
    defer { f.remove() }
    try legacy.write(to: f.config)
    var edited = try Configuration.parse(legacy)
    edited.innerGap = 4
    let handEdit = try edited.encoded()
    let url = f.config

    var store = ConfigurationStore(url: url)
    store.steps = [
      { json in
        json["version"] = 1
        try? handEdit.write(to: url)  // Saved in an editor while Ballast upgrades the file.
      }
    ]
    #expect(throws: ConfigurationStore.StaleFile.self) { try store.load() }
    #expect(try Data(contentsOf: url) == handEdit)
    #expect(f.backupNames().isEmpty)

    // The newer file is current, so the next load takes it as it is.
    try store.load()
    #expect(store.active == edited)
    #expect(store.migration == nil)
    #expect(try Data(contentsOf: url) == handEdit)
  }

  @Test func deletedFileIsNotRecreatedDuringMigration() throws {
    let f = try Folder()
    defer { f.remove() }
    let url = f.config
    try legacy.write(to: url)
    var store = ConfigurationStore(url: url)
    store.steps = [
      {
        $0["version"] = 1
        try? FileManager.default.removeItem(at: url)
      }
    ]
    #expect(throws: ConfigurationStore.StaleFile.self) { try store.load() }
    #expect(!store.hasFile)
  }

  @Test(arguments: [false, true])
  func editOrDeletionAtUpgradeExchangeSurvives(deleted: Bool) throws {
    let f = try Folder()
    defer { f.remove() }
    try legacy.write(to: f.config)
    let edit = try Configuration.defaults.encoded()
    var store = ConfigurationStore(url: f.config)
    let exchange = store.exchange
    var first = true
    store.exchange = { staged, target in
      if first {
        first = false
        if deleted {
          try FileManager.default.removeItem(at: target)
        } else {
          try edit.write(to: target, options: .atomic)
        }
      }
      try exchange(staged, target)
    }

    let stale = #expect(throws: ConfigurationStore.StaleFile.self) { try store.load() }
    #expect(stale?.found == (deleted ? Data() : edit))
    #expect(store.migration == nil)
    #expect(store.active == .defaults)
    if deleted {
      #expect(!store.hasFile)
    } else {
      #expect(try Data(contentsOf: f.config) == edit)
    }
    let name = try #require(f.backupNames().first)
    #expect(try Data(contentsOf: f.backups.appending(path: name)) == legacy)
  }

  @Test func anotherEditDuringRollbackKeepsBothExternalFiles() throws {
    let f = try Folder()
    defer { f.remove() }
    try legacy.write(to: f.config)
    let first = try Configuration.defaults.encoded()
    let second = Data("editing".utf8)
    var store = ConfigurationStore(url: f.config)
    let exchange = store.exchange
    var displaced: URL?
    store.exchange = { staged, target in
      try first.write(to: target, options: .atomic)
      try exchange(staged, target)
      displaced = staged
      try second.write(to: target, options: .atomic)
    }

    let error = #expect(throws: ConfigurationError.self) { try store.load() }
    let saved = try #require(displaced)
    #expect(error?.description.contains(saved.path) == true)
    #expect(try Data(contentsOf: saved) == first)
    #expect(try Data(contentsOf: f.config) == second)
    #expect(store.migration == nil)
  }

  @Test(arguments: [false, true])
  func reloadNeverReplacesTheFileOnceItsBackupIsGone(atExchange: Bool) throws {
    let f = try Folder()
    defer { f.remove() }
    try legacy.write(to: f.config)
    try FileManager.default.createDirectory(at: f.backups, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.dir.path)
    var store = ConfigurationStore(url: f.config)
    #expect(SessionStart.launch(&store, recovery: f.recovery) == .manage(RecoveryState()))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.dir.path)
    let backup = f.backups.appending(path: try #require(f.backupNames().first))

    // A cleanup removes the backup the retry reuses: while staging, or as the files swap.
    let exchange = store.exchange
    if atExchange {
      store.exchange = { staged, target in
        try? FileManager.default.removeItem(at: backup)
        try exchange(staged, target)
      }
    } else {
      store.afterStaging = { try? FileManager.default.removeItem(at: backup) }
    }
    #expect(SessionStart.reload(&store, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(store.active == (try Configuration.parse(legacy)))
    #expect(store.warning?.contains("not upgraded: the backup of the original") == true)
    #expect(store.migration == nil)
    #expect(try Data(contentsOf: f.config) == legacy)
    #expect(
      try FileManager.default.contentsOfDirectory(atPath: f.dir.path).sorted() == [
        "backups", "config.json",
      ])

    store.exchange = exchange
    store.afterStaging = {}
    #expect(SessionStart.reload(&store, recovery: f.recovery) == .manage(RecoveryState()))
    #expect(store.warning == nil)
    #expect(try Data(contentsOf: #require(store.migration?.backup)) == legacy)
    #expect(try Configuration.decode(Data(contentsOf: f.config)).declaredVersion == 1)
  }

  @Test func keepingAChangeOverALegacyFileBacksItUpFirst() throws {
    let f = try Folder()
    defer { f.remove() }
    var store = ConfigurationStore(url: f.config)
    try store.load()
    try legacy.write(to: f.config)
    let held = ConfigurationStore.HeldEdit(
      change: { $0.innerGap = 4 }, destinations: [:], file: legacy)

    let kept = try store.keep(held, over: store.active, recovery: f.recovery, moveSaved: false)
    #expect(kept.innerGap == 4)
    let names = f.backupNames()
    try #require(names.count == 1)
    let notice = try #require(store.migration)
    #expect(notice.backup == f.backups.appending(path: names[0]))
    #expect(notice.description.contains(notice.backup.path))
    #expect(notice.description.contains("quit Ballast and copy that file over \(f.config.path)"))
    #expect(try Data(contentsOf: f.backups.appending(path: names[0])) == legacy)
  }
}
