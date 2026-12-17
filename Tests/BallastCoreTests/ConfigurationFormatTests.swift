import BallastCore
import Foundation
import Testing

/// A format 1 body with only the keys the first release wrote; `version` is spliced in.
private func file(version: String?) -> Data {
  let head = version.map { #""version": \#($0), "# } ?? ""
  return Data(
    """
    {\(head)"spaces": [{"id": 3, "name": "Mail"}, {"id": 1, "name": "Code"}],
     "setups": [{"builtIn": true, "externals": 1, "spaces": [
       {"space": 1, "display": "external-1", "layout": "bsp"},
       {"space": 3, "display": "builtin", "layout": "stack"}]}],
     "shortcuts": [{"action": "focus-space-1", "keys": "ctrl+1"}],
     "appRules": [{"bundleID": "com.apple.mail", "space": 3, "policy": "tile"}]}
    """.utf8)
}

private func issues(_ data: Data) -> [ConfigurationIssue] {
  do {
    _ = try Configuration.decode(data)
    return []
  } catch {
    return error.issues
  }
}

@Suite struct ConfigurationFormatTests {
  @Test func onlySpacesAreRequiredAndEveryListIsWritten() throws {
    let minimal = Data(#"{"version":1,"spaces":[{"id":3,"name":"Mail"}]}"#.utf8)
    let config = try Configuration.parse(minimal)
    #expect(config == Configuration(spaces: [.init(id: 3, name: "Mail")]))
    let json = try #require(JSONSerialization.jsonObject(with: config.encoded()) as? [String: Any])
    #expect((json["spaces"] as? [Any])?.count == 1)
    for key in ["setups", "shortcuts", "appRules"] {
      #expect((json[key] as? [Any])?.isEmpty == true)
    }
    #expect(issues(Data(#"{"version":1}"#.utf8)).map(\.path) == ["spaces"])
  }

  @Test func unversionedLegacyFileReadsAsFormatOneAndIsRecognized() throws {
    let legacy = try Configuration.decode(file(version: nil))
    let current = try Configuration.decode(file(version: "1"))
    #expect(legacy.declaredVersion == nil)
    #expect(current.declaredVersion == 1)
    #expect(legacy.configuration == current.configuration)
    #expect(legacy.configuration.version == Configuration.currentVersion)
    #expect(legacy.configuration.spaces.map(\.id) == [3, 1])
    #expect(legacy.configuration.innerGap == Configuration.defaultGap)
  }

  @Test func currentFileRoundTripsAndEveryWriteIsCurrent() throws {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "ballast-\(UUID().uuidString)/config.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try file(version: nil).write(to: url)

    var store = ConfigurationStore(url: url)
    try store.load()  // Loading upgrades the legacy file, keeping its original bytes aside.
    #expect(try store.read().declaredVersion == Configuration.currentVersion)
    #expect(try store.migration.map { try Data(contentsOf: $0.backup) } == file(version: nil))

    try store.save(store.active)
    let written = try store.read()
    #expect(written.declaredVersion == Configuration.currentVersion)
    #expect(written.configuration == store.active)
    #expect(try Configuration.parse(written.configuration.encoded()) == written.configuration)
  }

  @Test func newerMalformedAndUnknownFormatsAreRefusedWithActionableMessages() {
    let newer = issues(file(version: "2"))
    #expect(newer.map(\.path) == ["version"])
    #expect(newer.first?.message.contains("newer Ballast") == true)
    #expect(newer.first?.message.contains("Update Ballast") == true)
    // Newer files are refused before their body is read: no field errors from a new shape.
    #expect(issues(Data(#"{"version": 9, "spaces": "anything"}"#.utf8)).map(\.path) == ["version"])

    #expect(issues(file(version: "0")).map(\.path) == ["version"])
    #expect(issues(file(version: "-1")).map(\.path) == ["version"])
    #expect(issues(file(version: #""1""#)).map(\.path) == ["version"])
    #expect(!issues(file(version: "1.5")).isEmpty)
    #expect(issues(Data("{ not json".utf8)).map(\.path) == [""])
    #expect(issues(Data("[]".utf8)).map(\.path) == [""])
    #expect(issues(Data("{}".utf8)).map(\.path) == ["spaces"])
  }

  @Test func invalidFilesNeverReplaceDiskAndKeepEmergencyRecovery() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "config.json")
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var state = RecoveryState()
    state.spaces = [.init(id: 3, windows: [WindowKey(pid: 1, started: 1, number: 2)])]
    try recovery.save(state)
    let savedRecovery = try Data(contentsOf: recovery.url)

    for bad in [file(version: "2"), file(version: "0"), Data("{ not json".utf8), Data("{}".utf8)] {
      try bad.write(to: url)
      var store = ConfigurationStore(url: url)
      guard case .hold = SessionStart.launch(&store, recovery: recovery) else {
        Issue.record("\(String(decoding: bad.prefix(16), as: UTF8.self)) started management")
        continue
      }
      #expect(throws: (any Error).self) { try store.save(.defaults) }
      #expect(try Data(contentsOf: url) == bad)
      #expect(try Data(contentsOf: recovery.url) == savedRecovery)
      // Held, a reopened Ballast still reads the last session's hidden windows.
      #expect(try recovery.load() == state)
    }

    try file(version: nil).write(to: url)
    var store = ConfigurationStore(url: url)
    #expect(SessionStart.launch(&store, recovery: recovery) == .manage(state))
    #expect(try store.read().declaredVersion == Configuration.currentVersion)
    #expect(try Data(contentsOf: recovery.url) == savedRecovery)
  }
}
