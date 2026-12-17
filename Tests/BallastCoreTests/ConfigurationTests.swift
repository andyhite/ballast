import BallastCore
import Darwin
import Foundation
import Testing

/// Four setups, every one of the seven layouts, shortcuts and app rules.
private let fixture = """
  {
    "version": 1,
    "spaces": [
      {"id": 10, "name": "Code"}, {"id": 11, "name": "Web"}, {"id": 12, "name": "Chat"},
      {"id": 13, "name": "Notes"}
    ],
    "setups": [
      {"builtIn": true, "externals": 0, "spaces": [
        {"space": 10, "display": "builtin", "layout": "stack"},
        {"space": 11, "display": "builtin", "layout": "monocle"}
      ]},
      {"builtIn": true, "externals": 1, "spaces": [
        {"space": 10, "display": "external-1", "layout": "bsp"},
        {"space": 12, "display": "builtin", "layout": "floating"}
      ]},
      {"builtIn": false, "externals": 1, "spaces": [
        {"space": 13, "display": "external-1", "layout": "grid"}
      ]},
      {"builtIn": true, "externals": 2, "spaces": [
        {"space": 10, "display": "external-1", "layout": "track"},
        {"space": 11, "display": "external-2", "layout": "scrolling"},
        {"space": 12, "display": "builtin", "layout": "stack"}
      ]}
    ],
    "shortcuts": [{"action": "layout-grid", "keys": "ctrl+opt+g"}],
    "appRules": [
      {"bundleID": "com.apple.Safari", "space": 11, "policy": "tile"},
      {"bundleID": "com.apple.calculator", "policy": "float"}
    ]
  }
  """

private func data(_ s: String) -> Data { Data(s.utf8) }

private func paths(_ json: String) -> [String] {
  do {
    _ = try Configuration.parse(data(json))
    return []
  } catch {
    return error.issues.map(\.path)
  }
}

/// The fixture with `old` replaced by `new` exactly once.
private func edited(_ old: String, _ new: String) -> String {
  precondition(fixture.contains(old))
  return fixture.replacingOccurrences(of: old, with: new)
}

private func tempURL() -> URL {
  FileManager.default.temporaryDirectory
    .appending(path: "ballast-\(UUID().uuidString)/config.json")
}

@Suite struct ConfigurationTests {
  @Test func fourSetupFixtureRoundTripsWithAllSevenLayouts() throws {
    let config = try Configuration.parse(data(fixture))
    #expect(config.setups.count == 4)
    let used = Set(config.setups.flatMap(\.spaces).map(\.layout))
    #expect(used == Set(LayoutName.all.map(\.rawValue)))
    #expect(used.count == 7)

    let again = try Configuration.parse(config.encoded())
    #expect(again == config)
    #expect(try again.encoded() == config.encoded())

    let docked = DisplaySetup(hasBuiltIn: true, externalCount: 2)
    #expect(
      config.mapping(for: docked)?.assignments[config.spaceOrder[1]]
        == SpaceAssignment(role: .external(2), layout: .scrolling))
    #expect(config.mapping(for: DisplaySetup(hasBuiltIn: false, externalCount: 2)) == nil)
  }

  @Test func gapsDefaultWhenAbsentRoundTripAndStayInBounds() throws {
    let old = try Configuration.parse(data(fixture))
    #expect(old.innerGap == 8 && old.outerGap == 8)

    var config = old
    config.setInnerGap(12)
    config.setOuterGap(0)
    let again = try Configuration.parse(config.encoded())
    #expect(again.innerGap == 12 && again.outerGap == 0)

    config.setInnerGap(500)
    config.setOuterGap(-3)
    #expect(config.innerGap == 64 && config.outerGap == 0)

    #expect(paths(edited(#""version": 1,"#, #""version": 1, "innerGap": 65,"#)) == ["innerGap"])
    #expect(paths(edited(#""version": 1,"#, #""version": 1, "outerGap": -1,"#)) == ["outerGap"])
  }

  @Test(arguments: ["slide", "pop", "fade"])
  func retiredBarAnimationPreservesAutoHide(_ style: String) throws {
    let input = edited(
      #""version": 1,"#, #""version": 1, "barAutoHide": true, "barAnimation": "\#(style)","#)
    let config = try Configuration.parse(data(input))
    #expect(config.barAutoHide)
    #expect(try !String(decoding: config.encoded(), as: UTF8.self).contains("barAnimation"))
  }

  @Test func borderAndLayoutPreferencesDefaultWhenAbsentAndRoundTrip() throws {
    let old = try Configuration.parse(data(fixture))
    #expect(old.borderColor == nil && old.borderWidth == 2)
    #expect(old.layouts == LayoutPreferences())
    #expect(old.windowSnapshots == false)
    #expect(old.barPlacement == .centered)
    #expect(!old.barAutoHide)
    #expect(old.barTint == 25)
    #expect(old.barTintColor == nil)
    #expect(Configuration.barTintRange == 0...60)
    #expect(paths(edited(#""version": 1,"#, #""version": 1, "barTint": 61,"#)) == ["barTint"])
    #expect(paths(edited(#""version": 1,"#, #""version": 1, "barTint": -1,"#)) == ["barTint"])
    #expect(Configuration.borderWidthRange == 1...8)

    var config = old
    config.borderColor = "#1a2B3c"
    config.borderWidth = 8
    config.windowSnapshots = true
    config.barPlacement = .edges
    config.barAutoHide = true
    config.barTint = 60
    config.barTintColor = "#1a2B3c"
    #expect(try Configuration.parse(config.encoded()) == config)
    config.barTintColor = Configuration.accentTint
    #expect(try Configuration.parse(config.encoded()) == config)
    config.barTintColor = nil
    config.layouts.stackWidth = 80
    config.layouts.stackPrimaryRight = true
    config.layouts.floatingKeepInside = true
    config.layouts.floatingCenterOnRecovery = true
    config.layouts.monocleUseGaps = false
    config.layouts.monocleWidth = 70
    config.layouts.monocleHeight = 85
    config.layouts.bspFirstSplit = .rows
    config.layouts.bspRatio = 60
    config.layouts.gridColumns = 8
    config.layouts.gridStretchLastRow = false
    config.layouts.trackRows = true
    config.layouts.trackGroupSize = 3
    config.layouts.scrollingWidth = 100
    config.layouts.scrollingFocusFirst = true
    config.layouts.scrollingCenter = true
    #expect(try Configuration.parse(config.encoded()) == config)

    var reset = config.layouts
    reset.reset(.monocle)
    #expect(reset.monocleWidth == 100 && reset.monocleHeight == 100 && reset.monocleUseGaps)
    #expect(reset.stackPrimaryRight && reset.stackWidth == 80)
    for layout in LayoutName.all { reset.reset(layout) }
    #expect(reset == LayoutPreferences())
  }

  @Test func partialLayoutPreferencesKeepDefaultsForOmittedFields() throws {
    let json = edited(#""version": 1,"#, #""version": 1, "layouts": {"gridColumns": 3},"#)
    let config = try Configuration.parse(data(json))
    var expected = LayoutPreferences()
    expected.gridColumns = 3
    #expect(config.layouts == expected)
  }

  @Test func rejectsMalformedBorderAndLayoutPreferences() {
    func bad(_ extra: String) -> [String] {
      paths(edited(#""version": 1,"#, #""version": 1, \#(extra),"#))
    }
    #expect(bad(#""borderColor": "red""#) == ["borderColor"])
    #expect(bad(##""borderColor": "#12345""##) == ["borderColor"])
    #expect(bad(##""borderColor": "#12345G""##) == ["borderColor"])
    #expect(bad(#""borderColor": 5"#) == ["borderColor"])
    #expect(bad(#""barTintColor": "red""#) == ["barTintColor"])
    #expect(bad(##""barTintColor": "#12345""##) == ["barTintColor"])
    #expect(bad(##""barTintColor": "#12345G""##) == ["barTintColor"])
    #expect(bad(#""barTintColor": 5"#) == ["barTintColor"])
    #expect(bad(#""barTintColor": "accent""#).isEmpty)
    #expect(bad(##""barTintColor": "#3478f6""##).isEmpty)
    #expect(bad(#""borderWidth": 0"#) == ["borderWidth"])
    #expect(bad(#""borderWidth": 9"#) == ["borderWidth"])
    #expect(bad(#""borderWidth": "2""#) == ["borderWidth"])
    #expect(bad(#""layouts": {"stackWidth": 19}"#) == ["layouts.stackWidth"])
    #expect(bad(#""layouts": {"stackWidth": 81}"#) == ["layouts.stackWidth"])
    #expect(bad(#""layouts": {"monocleWidth": 101}"#) == ["layouts.monocleWidth"])
    #expect(bad(#""layouts": {"monocleHeight": 19}"#) == ["layouts.monocleHeight"])
    #expect(bad(#""layouts": {"bspRatio": 81}"#) == ["layouts.bspRatio"])
    #expect(bad(#""layouts": {"trackGroupSize": 0}"#) == ["layouts.trackGroupSize"])
    #expect(bad(#""layouts": {"trackGroupSize": 7}"#) == ["layouts.trackGroupSize"])
    #expect(bad(#""layouts": {"gridColumns": 9}"#) == ["layouts.gridColumns"])
    #expect(bad(#""layouts": {"gridColumns": -1}"#) == ["layouts.gridColumns"])
    #expect(bad(#""layouts": {"scrollingWidth": 101}"#) == ["layouts.scrollingWidth"])
    #expect(bad(#""layouts": {"trackRows": 1}"#) == ["layouts.trackRows"])
    #expect(bad(#""layouts": {"bspFirstSplit": "diagonal"}"#) == ["layouts.bspFirstSplit"])
    #expect(bad(#""layouts": "wide""#) == ["layouts"])
    #expect(bad(#""layouts": {"stackWidth": 20, "scrollingWidth": 20, "gridColumns": 0}"#) == [])
  }

  @Test func rejectsDuplicateIDs() {
    #expect(
      paths(
        edited(
          #"{"id": 13, "name": "Notes"}"#,
          #"{"id": 13, "name": "Notes"}, {"id": 11, "name": "Copy"}"#))
        == ["spaces[4].id"])
    #expect(
      paths(edited(#""builtIn": false, "externals": 1"#, #""builtIn": true, "externals": 1"#))
        == ["setups[2]"])
    #expect(
      paths(
        edited(
          #""action": "layout-grid", "keys": "ctrl+opt+g"}"#,
          #""action": "layout-grid", "keys": "ctrl+a"}, {"action": "layout-grid", "keys": "ctrl+b"}"#
        ))
        == ["shortcuts[1].action"])
    #expect(
      paths(edited(#""com.apple.calculator""#, #""com.apple.Safari""#)) == ["appRules[1].bundleID"])
  }

  @Test func rejectsDanglingReferences() {
    #expect(
      paths(
        edited(#"{"space": 13, "display": "external-1""#, #"{"space": 99, "display": "external-1""#)
      )
        == ["setups[2].spaces[0].space"])
    #expect(
      paths(edited(#""space": 11, "policy""#, #""space": 42, "policy""#)) == ["appRules[0].space"])
  }

  @Test func rejectsAmbiguousOrMissingDisplayAssignments() {
    #expect(
      paths(
        edited(
          #"{"space": 12, "display": "builtin", "layout": "floating"}"#,
          #"{"space": 10, "display": "builtin", "layout": "floating"}"#))
        == ["setups[1].spaces[1].space"])
    #expect(
      paths(
        edited(#"{"space": 13, "display": "external-1""#, #"{"space": 13, "display": "external-2""#)
      )
        == ["setups[2].spaces[0].display"])
    #expect(
      paths(edited(#""builtIn": false, "externals": 1"#, #""builtIn": false, "externals": 0"#))
        == ["setups[2].externals"])
  }

  @Test func rejectsUnknownLayoutWithTheAllowedNames() throws {
    let error = #expect(throws: ConfigurationError.self) {
      try Configuration.parse(data(edited(#""layout": "grid""#, #""layout": "columns""#)))
    }
    #expect(error?.issues.map(\.path) == ["setups[2].spaces[0].layout"])
    #expect(
      error?.description.contains("stack, floating, monocle, bsp, grid, track, scrolling") == true)
  }

  @Test func rejectsUnsupportedFormats() {
    #expect(paths(edited(#""version": 1"#, #""version": 2"#)) == ["version"])
    #expect(paths(edited(#""version": 1"#, #""version": 0"#)) == ["version"])
    #expect(paths(edited(#""policy": "float""#, #""policy": "maybe""#)) == ["appRules[1].policy"])
    #expect(paths(edited(#""name": "Web""#, #""name": 5"#)) == ["spaces[1].name"])
    #expect(paths("{ not json") == [""])
    #expect(paths(#"{"version": 1}"#) == ["spaces"])
  }

  @Test func firstRunWritesWorkingDefaults() throws {
    var store = ConfigurationStore(url: tempURL())
    try store.load()
    #expect(store.active == .defaults)
    #expect(Configuration.defaults.validate().isEmpty)
    #expect(try Configuration.parse(Data(contentsOf: store.url)) == .defaults)
  }

  @Test(
    arguments: [true, false],
    [
      (
        #""version": 1,"#,
        #""barAutohide": true, "layouts": {"future": [null, {"scale": 1.2300}]},"#,
        "barAutohide, layouts.future"
      ),
      (#""id": 11"#, #""future": null,"#, "spaces[1].future"),
      (#""externals": 2"#, #""future": true,"#, "setups[3].future"),
      (#""layout": "floating""#, #""future": {},"#, "setups[1].spaces[1].future"),
      (#""action": "layout-grid""#, #""future": [],"#, "shortcuts[0].future"),
      (#""policy": "float""#, #""matches": {"value": "Help"},"#, "appRules[1].matches"),
      (#""policy": "float""#, #""Space": 3,"#, "appRules[1].Space"),
      (#""field": "title""#, #""future": 1.2300,"#, "appRules[0].match.future"),
    ])
  func unknownKeysAllowManagementButPreventLossyWrites(
    versioned: Bool, example: (String, String, String)
  ) throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    let (anchor, extra, path) = example
    let match = #""match": {"field": "title", "comparison": "equals", "value": "Help"},"#
    let clean = edited(#""policy": "tile""#, match + #""policy": "tile""#)
    var json = clean.replacingOccurrences(of: anchor, with: extra + anchor)
    if !versioned { json = json.replacingOccurrences(of: #""version": 1,"#, with: "") }
    let original = data(json)
    try original.write(to: url)
    var store = ConfigurationStore(url: url)
    #expect(SessionStart.launch(&store, recovery: recovery) == .manage(RecoveryState()))
    let known = try Configuration.parse(data(clean))
    #expect(store.active == known)
    let warning = try #require(store.warning)
    #expect(warning.contains("Unknown keys in config.json: \(path)."))
    var next = known
    next.innerGap = 20
    let refusal = #expect(throws: ConfigurationError.self) { try store.save(next) }
    #expect(refusal?.description == warning)
    #expect(store.active == known)
    #expect(try Data(contentsOf: url) == original)

    // Only the unknown keys change. Reload must still clear and restore the warning.
    try data(clean).write(to: url, options: .atomic)
    try store.accept(try store.read())
    #expect(store.warning == nil)
    try original.write(to: url, options: .atomic)
    let stale = #expect(throws: ConfigurationStore.StaleFile.self) { try store.save(next) }
    let held = ConfigurationStore.HeldEdit(
      change: { $0.innerGap = 20 }, destinations: [:], file: try #require(stale?.found))
    let heldRefusal = #expect(throws: ConfigurationError.self) {
      try store.keep(held, over: known, recovery: recovery, moveSaved: false)
    }
    #expect(heldRefusal?.description == warning)
    try store.accept(try store.read())
    #expect(store.warning == warning)
    #expect(try Data(contentsOf: url) == original)
  }

  @Test(arguments: [false, true])
  func unreadableFilesHoldLaunchAndPreserveRunningConfig(fifo: Bool) throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    var store = ConfigurationStore(url: url)
    try store.load()
    let running = try Configuration.parse(data(fixture))
    try store.save(running)
    try FileManager.default.removeItem(at: url)
    if fifo {
      try #require(mkfifo(url.path, 0o600) == 0)
    } else {
      var bytes = data(fixture)
      bytes.append(Data(repeating: 32, count: 1_048_577 - bytes.count))
      try bytes.write(to: url)
    }

    let error = #expect(throws: ConfigurationError.self) { try store.read() }
    #expect(error?.description.contains("cannot read \(url.path)") == true)
    #expect(error?.description.contains(fifo ? "regular file" : "1 MiB") == true)
    #expect(throws: ConfigurationError.self) { try store.save(.defaults) }
    #expect(store.active == running)
    var cold = ConfigurationStore(url: url)
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    guard case .hold(let reason) = SessionStart.launch(&cold, recovery: recovery) else {
      Issue.record("started management with an unreadable configuration")
      return
    }
    #expect(reason.contains("cannot read \(url.path)"))
  }

  @Test func symlinkAtByteLimitLoadsAndOversizedSavePreservesIt() throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let target = dir.appending(path: "target.json")
    var bytes = data(fixture)
    bytes.append(Data(repeating: 32, count: 1_048_576 - bytes.count))
    try bytes.write(to: target)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
    var store = ConfigurationStore(url: url)
    try store.load()
    #expect(store.active == (try Configuration.parse(data(fixture))))
    var edited = store.active
    edited.spaces[0].name = String(repeating: "a", count: 1_048_576)
    #expect(throws: ConfigurationError.self) { try store.save(edited) }
    #expect(try Data(contentsOf: target) == bytes)
  }

  @Test func neverOverwritesMalformedOrNewerFileAndKeepsLastValid() throws {
    var store = ConfigurationStore(url: tempURL())
    try store.load()
    let valid = try Configuration.parse(data(fixture))
    try store.save(valid)

    for bad in [edited(#""version": 1"#, #""version": 2"#), "{ not json", edited("Chat", "Chat\"")]
    {
      try data(bad).write(to: store.url)
      #expect(throws: ConfigurationError.self) { try store.load() }
      #expect(store.active == valid)
      #expect(throws: ConfigurationError.self) { try store.save(.defaults) }
      #expect(try Data(contentsOf: store.url) == data(bad))
      #expect(store.active == valid)
    }
    let leftovers = try FileManager.default.contentsOfDirectory(
      atPath: store.url.deletingLastPathComponent().path)
    #expect(leftovers == ["config.json"])
  }

  @Test func coldLoadOfAnExistingBadFileHoldsAndWritesNeitherFile() throws {
    let url = tempURL()
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var state = RecoveryState()
    state.spaces = [.init(id: 13, windows: [WindowKey(pid: 1, started: 1, number: 2)])]
    try recovery.save(state)
    let savedRecovery = try Data(contentsOf: recovery.url)

    let unreadable = {
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
    }
    let bad: [(String, () throws -> Void)] = [
      ("{ not json", {}), (edited(#""version": 1"#, #""version": 2"#), {}), (fixture, unreadable),
    ]
    for (contents, damage) in bad {
      try data(contents).write(to: url)
      try damage()
      defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
      }
      var store = ConfigurationStore(url: url)
      guard case .hold(let why) = SessionStart.launch(&store, recovery: recovery) else {
        Issue.record("\(contents.prefix(12)) started management")
        continue
      }
      #expect(why.contains("Reload Config"))
      #expect(throws: (any Error).self) { try store.save(.defaults) }
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
      #expect(try Data(contentsOf: url) == data(contents))
      #expect(try Data(contentsOf: recovery.url) == savedRecovery)
    }

    // A missing file next to a session that still has windows is not a first run: held,
    // nothing written. Once those windows are verifiably closed, it is: defaults written,
    // the recovery file left as it was.
    try FileManager.default.removeItem(at: url)
    var store = ConfigurationStore(url: url)
    guard case .hold = SessionStart.launch(&store, recovery: recovery) else {
      Issue.record("a missing file next to a session started management")
      return
    }
    #expect(!FileManager.default.fileExists(atPath: url.path))
    var closed = state
    closed.spaces[0].windows = []
    #expect(
      SessionStart.launch(&store, recovery: recovery, started: { _ in 1 }, alive: [])
        == .manage(closed))
    #expect(try Configuration.parse(Data(contentsOf: url)) == .defaults)
    #expect(try Data(contentsOf: recovery.url) == savedRecovery)
  }

  @Test func savingAnInvalidConfigurationChangesNothing() throws {
    var store = ConfigurationStore(url: tempURL())
    try store.load()
    let before = try Data(contentsOf: store.url)
    var invalid = Configuration.defaults
    invalid.spaces.append(invalid.spaces[0])
    #expect(throws: ConfigurationError.self) { try store.save(invalid) }
    #expect(try Data(contentsOf: store.url) == before)
    #expect(store.active == .defaults)
  }

  @Test func jsonHoldsNoRuntimeWindowData() throws {
    let allowed: Set<String> = [
      "version", "spaces", "id", "name", "setups", "builtIn", "externals", "space", "display",
      "layout", "shortcuts", "action", "keys", "appRules", "bundleID", "policy", "innerGap",
      "outerGap", "borderColor", "borderWidth", "windowSnapshots", "barPlacement", "barTint",
      "barAutoHide", "layouts",
      "stackWidth",
      "floatingKeepInside",
      "monocleUseGaps", "bspFirstSplit", "gridColumns", "trackRows", "scrollingWidth",
      "stackPrimaryRight", "floatingCenterOnRecovery", "monocleWidth", "monocleHeight",
      "bspRatio", "gridStretchLastRow", "trackGroupSize", "scrollingFocusFirst", "scrollingCenter",
    ]
    func keys(_ value: Any) -> Set<String> {
      if let dict = value as? [String: Any] {
        return dict.reduce(into: Set(dict.keys)) { $0.formUnion(keys($1.value)) }
      }
      return (value as? [Any])?.reduce(into: []) { $0.formUnion(keys($1)) } ?? []
    }
    for config in [Configuration.defaults, try Configuration.parse(data(fixture))] {
      let json = try JSONSerialization.jsonObject(with: config.encoded())
      #expect(keys(json).isSubset(of: allowed))
    }
  }

  @Test func editingOneMappingPreservesEveryUnrelatedSetup() throws {
    var store = ConfigurationStore(url: tempURL())
    try store.load()
    try store.save(Configuration.parse(data(fixture)))
    let original = store.active

    var config = original
    let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
    var mapping = try #require(config.mapping(for: docked))
    mapping.assignments[config.spaceOrder[0]]?.layout = .grid
    config.setMapping(mapping, for: docked)
    try store.save(config)

    var reloaded = ConfigurationStore(url: store.url)
    try reloaded.load()
    let after = reloaded.active
    #expect(after.setups[1].spaces[0].layout == "grid")
    #expect(after.setups[1].spaces[1] == original.setups[1].spaces[1])
    for i in [0, 2, 3] { #expect(after.setups[i] == original.setups[i]) }
    #expect(after.spaces == original.spaces)
    #expect(after.shortcuts == original.shortcuts)
    #expect(after.appRules == original.appRules)
  }

  /// A file with `ids` and, when given, `nextSpaceID`; `externals` sets one saved setup.
  private func limitFile(_ ids: [UInt64], next: UInt64? = nil, externals: Int? = nil) -> String {
    let spaces = ids.map { #"{"id": \#($0), "name": "S\#($0)"}"# }.joined(separator: ", ")
    let setups = externals.map { #"{"builtIn": true, "externals": \#($0), "spaces": []}"# } ?? ""
    let nextField = next.map { #", "nextSpaceID": \#($0)"# } ?? ""
    return #"{"version": 1, "spaces": [\#(spaces)], "setups": [\#(setups)], "#
      + #""shortcuts": [], "appRules": []\#(nextField)}"#
  }

  @Test func spaceIDsAtTheLimitParseAndExhaustWithoutTrapping() throws {
    let top = UInt64.max
    // Legacy file without nextSpaceID: the next ID follows the highest.
    var legacy = try Configuration.parse(data(limitFile([1, 2])))
    #expect(try legacy.addSpace().rawValue == 3)
    #expect(legacy.nextSpaceID == 4)

    // The maximum, or its predecessor, as a Space ID: valid, but no ID is left to hand out.
    for ids in [[1, top], [1, top - 1]] as [[UInt64]] {
      var config = try Configuration.parse(data(limitFile(ids)))
      #expect(config.reservedSpaceID == top)
      let before = config
      #expect(throws: SpaceIDsExhausted()) { try config.addSpace() }
      #expect(config == before)
    }

    // Explicit nextSpaceID at the predecessor hands it out once, then exhausts.
    var near = try Configuration.parse(data(limitFile([1], next: top - 1)))
    #expect(try near.addSpace().rawValue == top - 1)
    #expect(near.nextSpaceID == top)
    #expect(try Configuration.parse(near.encoded()) == near)
    let full = near
    #expect(throws: SpaceIDsExhausted()) { try near.addSpace() }
    #expect(near == full)

    // nextSpaceID at the maximum marks exhaustion, even beside a Space with that ID.
    for ids in [[1], [1, top]] as [[UInt64]] {
      var config = try Configuration.parse(data(limitFile(ids, next: top)))
      #expect(throws: SpaceIDsExhausted()) { try config.addSpace() }
    }

    // Below the highest Space ID is still invalid ordering.
    #expect(paths(limitFile([1, top], next: 5)) == ["nextSpaceID"])
    #expect(paths(limitFile([1, top - 1], next: top - 1)) == ["nextSpaceID"])
    #expect(paths(limitFile([1, 2], next: 2)) == ["nextSpaceID"])
    #expect(paths(#"{"version": 1, "spaces": [{"id": 18446744073709551616, "name": "A"}]}"#) != [])
  }

  @Test func collectionLimitsApplyToFilesAndSettings() throws {
    var config = Configuration(
      spaces: (1...128).map { .init(id: UInt64($0), name: "Space \($0)") })
    config.appRules = (1...1024).map { .init(bundleID: "org.example.\($0)", policy: .tile) }
    #expect(try Configuration.parse(config.encoded()) == config)

    func refused(_ next: Configuration, at path: String) throws {
      let bytes = try next.encoded()
      let error = #expect(throws: ConfigurationError.self) { try Configuration.decode(bytes) }
      #expect(error?.issues.map(\.path) == [path])
      #expect(next.validate().map(\.path) == [path])
    }
    var extra = config
    try extra.addSpace()
    try refused(extra, at: "spaces")
    extra = config
    extra.appRules.append(.init(bundleID: "org.example.extra", policy: .float))
    try refused(extra, at: "appRules")
    extra = config
    extra.shortcuts = Array(repeating: .init(action: "show-all", keys: "ctrl+a"), count: 513)
    try refused(extra, at: "shortcuts")
  }

  @Test(arguments: ["03", "+3"])
  func noncanonicalSpaceActionsAreUnknown(_ spelling: String) throws {
    var config = Configuration(spaces: [.init(id: 3, name: "Three")])
    config.shortcuts = [
      .init(action: "focus-space-3", keys: "ctrl+3"),
      .init(action: "focus-space-\(spelling)", keys: "ctrl+4"),
    ]
    let bytes = try config.encoded()
    let error = #expect(throws: ConfigurationError.self) { try Configuration.decode(bytes) }
    #expect(error?.issues.map(\.path) == ["shortcuts[1].action"])
    #expect(error?.description.contains("unknown action") == true)
  }

  @Test func externalCountIsBoundedBeforeAnyRoleIsBuilt() {
    #expect(DisplaySetup.maxExternals == 16)
    #expect(paths(limitFile([1], externals: 16)) == [])
    // Int.max would allocate one role per display if roles were built first.
    for externals in [17, Int.max] {
      let issues = Configuration.issues(limitFile([1], externals: externals))
      #expect(issues.map(\.path) == ["setups[0].externals"])
      #expect(issues.first?.message == "enter at most 16 external displays")
    }
    #expect(paths(limitFile([1], externals: Int.min)) == ["setups[0].externals"])
  }

  @Test func coldLoadAndReloadRefuseLimitBreakingFilesWithoutReplacingTheValidOne() throws {
    var store = ConfigurationStore(url: tempURL())
    defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
    let valid = data(limitFile([1, UInt64.max]))
    try FileManager.default.createDirectory(
      at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try valid.write(to: store.url)
    try store.load()
    let good = store.active
    #expect(good.spaces.map(\.id) == [1, UInt64.max])

    for bad in [limitFile([1], externals: Int.max), limitFile([1, UInt64.max], next: 3)] {
      try data(bad).write(to: store.url, options: .atomic)
      // Live reload.
      #expect(throws: ConfigurationError.self) { try store.read() }
      #expect(store.active == good)
      // Cold load.
      var cold = ConfigurationStore(url: store.url)
      #expect(throws: ConfigurationError.self) { try cold.load() }
      #expect(cold.active == .defaults)
      #expect(try Data(contentsOf: store.url) == data(bad))
    }
  }
}

extension Configuration {
  fileprivate static func issues(_ json: String) -> [ConfigurationIssue] {
    do {
      _ = try parse(Data(json.utf8))
      return []
    } catch {
      return error.issues
    }
  }
}
