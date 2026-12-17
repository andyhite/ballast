import Foundation
import Testing

@testable import BallastCore

private let panel = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982))
private let monitor = DisplayDescriptor(
  id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1512, y: 0, width: 2560, height: 1440))
private let laptop = DisplaySetup.common[0]
private let docked = DisplaySetup.common[1]
private let clamshell = DisplaySetup.common[2]
private let dual = DisplaySetup.common[3]

private func saved(_ config: Configuration) -> [DisplaySetup: SetupMapping] {
  Dictionary(
    uniqueKeysWithValues: config.setups.compactMap { e in
      config.mapping(for: e.setup).map { (e.setup, $0) }
    })
}

@Suite struct SettingsEditingTests {
  @Test func sameSpaceConfiguredDifferentlyOnAllFourSetupsIncludingOffline() throws {
    var config = Configuration.defaults
    let code = config.spaceOrder[1]
    // Docked is live; the other three are offline and edited from the setup picker.
    let wanted: [(DisplaySetup, SpaceAssignment)] = [
      (laptop, SpaceAssignment(role: .builtIn, layout: .monocle)),
      (docked, SpaceAssignment(role: .external(1), layout: .bsp)),
      (clamshell, SpaceAssignment(role: .external(1), layout: .grid)),
      (dual, SpaceAssignment(role: .external(2), layout: .track)),
    ]
    let before = Dictionary(
      uniqueKeysWithValues: wanted.map { ($0.0, config.resolution(for: $0.0)) })
    for (setup, assignment) in wanted { config.assign(assignment, to: code, in: setup) }

    let read = try Configuration.parse(config.encoded())
    for (setup, assignment) in wanted {
      let mapping = try #require(read.mapping(for: setup))
      #expect(mapping.assignments[code] == assignment, "\(setup.title)")
      // Seeding a never-saved setup keeps every other Space where it resolved before.
      for other in read.spaceOrder where other != code {
        let was = try #require(before[setup]?.spaces[other])
        #expect(mapping.assignments[other] == SpaceAssignment(role: was.role, layout: was.layout))
      }
    }
    #expect(dual.title(of: .external(1)) == "Left External Display")
    #expect(dual.title(of: .external(2)) == "Right External Display")
    #expect(docked.title(of: .external(1)) == "External Display")
  }

  /// A display chosen in Settings is the explicit assignment that lets the held temporary layout
  /// save, on one setup only.
  @Test func choosingADisplayForAnUnmappedSpaceUnblocksItsSave() throws {
    var config = Configuration.defaults
    config.assign(
      SpaceAssignment(role: .external(1), layout: .stack), to: config.spaceOrder[0], in: docked)
    let added = try config.addSpace()
    var working = WorkingLayouts()
    working.sync(setup: docked)
    let before = try config.encoded()
    let fallback = try #require(config.resolution(for: docked).spaces[added])
    #expect(fallback.isFallback)
    working.set(.grid, for: added, resolved: fallback)
    let blocked = config.resolution(for: docked)
    #expect(working.saveCheck(added, resolution: blocked, setup: docked) == .needsAssignment)
    #expect(!working.save(added, resolution: blocked, setup: docked, into: &config))
    #expect(try config.encoded() == before)

    config.assign(
      SpaceAssignment(role: .external(1), layout: fallback.layout), to: added, in: docked)
    let assigned = config.resolution(for: docked)
    #expect(working.save(added, resolution: assigned, setup: docked, into: &config))
    let read = try Configuration.parse(config.encoded())
    #expect(
      read.mapping(for: docked)?.assignments[added]
        == SpaceAssignment(role: .external(1), layout: .grid))
    #expect(read.mapping(for: laptop) == nil)  // a never-saved setup stays unsaved
  }

  @Test(arguments: [(laptop, ScreenRole.builtIn), (docked, ScreenRole.external(1))])
  func pickerLayoutIsRefusedUntilADisplayIsAssigned(setup: DisplaySetup, role: ScreenRole) throws {
    var config = Configuration.defaults
    try config.assign(\.role, role, to: config.spaceOrder[0], in: setup)
    let added = try config.addSpace()
    #expect(config.resolution(for: setup).spaces[added]?.isFallback == true)
    let before = try config.encoded()
    let beforeConfig = config

    #expect(throws: Configuration.AssignmentError.noDisplay) {
      try config.assign(\.layout, .grid, to: added, in: setup)
    }
    #expect(try config.encoded() == before)
    #expect(config == beforeConfig)

    try config.assign(\.role, role, to: added, in: setup)
    try config.assign(\.layout, .grid, to: added, in: setup)
    let read = try Configuration.parse(config.encoded())
    #expect(
      read.mapping(for: setup)?.assignments[added] == SpaceAssignment(role: role, layout: .grid))

    // Temporary layout saves too once the display is assigned.
    var working = WorkingLayouts()
    working.sync(setup: setup)
    let resolved = try #require(config.resolution(for: setup).spaces[added])
    working.set(.bsp, for: added, resolved: resolved)
    let assigned = config.resolution(for: setup)
    #expect(working.save(added, resolution: assigned, setup: setup, into: &config))
    #expect(config.mapping(for: setup)?.assignments[added]?.layout == .bsp)
  }

  @Test func layoutEditsOnANeverSavedSetupStillSeed() throws {
    var config = Configuration.defaults
    try config.assign(\.layout, .monocle, to: config.spaceOrder[1], in: clamshell)
    #expect(config.mapping(for: clamshell)?.assignments[config.spaceOrder[1]]?.layout == .monocle)
  }

  @Test func editingAnInactiveSetupNeverRearrangesTheLiveOne() {
    var config = Configuration.defaults
    var tracker = SetupTracker()
    let model = SpaceModel(names: config.spaces.map(\.name))
    tracker.displaysChanged([panel, monitor], model: model, saved: saved(config))
    let live = tracker.current

    for space in config.spaceOrder {
      config.assign(SpaceAssignment(role: .external(1), layout: .grid), to: space, in: clamshell)
      config.assign(SpaceAssignment(role: .builtIn, layout: .bsp), to: space, in: laptop)
    }
    let changed = tracker.displaysChanged([panel, monitor], model: model, saved: saved(config))
    #expect(!changed)
    #expect(tracker.current == live)
  }

  @Test func renameAndReorderKeepEveryAssignment() throws {
    var config = Configuration.defaults
    let code = config.spaceOrder[1]
    config.assign(SpaceAssignment(role: .external(1), layout: .bsp), to: code, in: docked)
    config.assign(SpaceAssignment(role: .builtIn, layout: .grid), to: code, in: laptop)
    let mappings = saved(config)

    try config.renameSpace(code, to: "Code")
    config.moveSpace(code, to: 3)
    #expect(config.spaces.last?.name == "Code")
    #expect(config.spaceOrder.last == code)
    let read = try Configuration.parse(config.encoded())
    for (setup, mapping) in mappings { #expect(read.mapping(for: setup) == mapping) }
  }

  @Test func renameRefusesAnotherSpacesNameAndDuplicatesStillLoad() throws {
    var config = Configuration.defaults
    let s = config.spaceOrder
    try config.renameSpace(s[0], to: "Mail")
    try config.renameSpace(s[1], to: "Web")
    try config.renameSpace(s[1], to: "Web")  // its own name
    let before = config
    #expect(throws: Configuration.SpaceNameTaken(name: "Web")) {
      try config.renameSpace(s[0], to: "Web")
    }
    #expect(config == before)

    // A hand-edited file with duplicate names keeps loading.
    config.spaces[0].name = "Web"
    #expect(config.validate().isEmpty)
    let loaded = try Configuration.parse(config.encoded())
    #expect(loaded.spaces.map(\.name).prefix(2) == ["Web", "Web"])
  }

  @Test func removingCarriesRulesAndShortcutsAndNeverReusesTheID() throws {
    var config = Configuration.defaults
    let s = config.spaceOrder
    config.assign(SpaceAssignment(role: .external(1), layout: .bsp), to: s[3], in: docked)
    config.appRules = [
      .init(bundleID: "com.apple.mail", space: s[3].rawValue, policy: .tile),
      .init(bundleID: "com.apple.calculator", policy: .float),
    ]
    config.shortcuts = [
      .init(action: "focus-space-\(s[3].rawValue)", keys: "ctrl+4"),
      .init(action: "send-to-space-\(s[3].rawValue)", keys: "ctrl+shift+4"),
      .init(action: "focus-space-\(s[0].rawValue)", keys: "ctrl+1"),
    ]
    #expect(config.validate().isEmpty)

    let removal = try config.removeSpace(s[3], into: s[0])
    #expect(removal.rules == ["com.apple.mail"])
    #expect(removal.shortcuts == ["send-to-space-\(s[3].rawValue)"])
    #expect(removal.droppedShortcuts == ["focus-space-\(s[3].rawValue)"])
    #expect(config.appRules[0].space == s[0].rawValue)
    #expect(
      config.shortcuts.map(\.action) == [
        "send-to-space-\(s[0].rawValue)", "focus-space-\(s[0].rawValue)",
      ])
    #expect(config.setups.flatMap(\.spaces).allSatisfy { $0.space != s[3].rawValue })
    #expect(try Configuration.parse(config.encoded()) == config)

    let added = try config.addSpace(named: "New")
    #expect(added != s[3])
    #expect(!s.contains(added))

    // s[3] was "Space 4"; with "New" as the fourth, the next default must not repeat a name.
    try config.renameSpace(s[1], to: "Space 5")
    let unnamed = try config.addSpace()
    let names = config.spaces.map(\.name)
    #expect(Set(names).count == names.count)
    #expect(config.spaces.last?.name == "Space 6")
    #expect(config.spaces.last?.id == unnamed.rawValue)
  }

  @Test func removalRefusesTheLastSpaceAndBadDestinations() throws {
    var config = Configuration.defaults
    let s = config.spaceOrder
    #expect(throws: Configuration.SpaceRemovalError.invalidDestination) {
      try config.removeSpace(s[0], into: s[0])
    }
    #expect(throws: Configuration.SpaceRemovalError.invalidDestination) {
      try config.removeSpace(s[0], into: SpaceID(rawValue: 99))
    }
    for id in s.dropFirst() { try config.removeSpace(id, into: s[0]) }
    #expect(throws: Configuration.SpaceRemovalError.lastSpace) {
      try config.removeSpace(s[0], into: s[1])
    }
    #expect(config.spaceOrder == [s[0]])
  }

  @Test func removingSeveralSpacesNeedsDestinationsThatStay() throws {
    var config = Configuration.defaults
    let s = config.spaceOrder
    // Into a Space being removed too, or one the file no longer lists: refused, unchanged.
    #expect(throws: Configuration.SpaceRemovalError.invalidDestination) {
      try config.removeSpaces([s[2]: s[3], s[3]: s[0]])
    }
    #expect(throws: Configuration.SpaceRemovalError.invalidDestination) {
      try config.removeSpaces([s[2]: SpaceID(rawValue: 99)])
    }
    #expect(config == .defaults)

    // A Space the file already dropped only keeps its ID reserved.
    config.spaces.removeAll { $0.id == s[3].rawValue }
    config.shortcuts.removeAll { $0.space == s[3].rawValue }
    for i in config.setups.indices {
      config.setups[i].spaces.removeAll { $0.space == s[3].rawValue }
    }
    try config.removeSpaces([s[2]: s[0], s[3]: s[1]])
    #expect(config.spaceOrder == [s[0], s[1]])
    #expect(config.nextSpaceID == s[3].rawValue + 1)
    #expect(config.validate().isEmpty)
  }

  @Test func keepingARemovalOverAnEditedFileCarriesRulesAndShortcutConflicts() throws {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "ballast-\(UUID().uuidString)/config.json")
    let dir = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    var store = ConfigurationStore(url: url)
    try store.load()
    let s = store.active.spaceOrder
    var running = store.active
    running.appRules = [.init(bundleID: "com.apple.mail", space: s[3].rawValue, policy: .tile)]
    running.shortcuts = [
      .init(action: "focus-space-\(s[3].rawValue)", keys: "ctrl+4"),
      .init(action: "send-to-space-\(s[3].rawValue)", keys: "ctrl+shift+4"),
      .init(action: "focus-space-\(s[0].rawValue)", keys: "ctrl+1"),
    ]
    try store.save(running)
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var state = RecoveryState()
    state.spaces = [.init(id: s[3].rawValue, windows: [WindowKey(pid: 1, started: 1, number: 1)])]
    try recovery.save(state)

    // Someone changes a gap by hand while Settings removes Space 4 into Space 1.
    var edited = running
    edited.innerGap = 20
    try edited.encoded().write(to: url, options: .atomic)
    let destinations = [s[3]: s[0]]
    let change: (inout Configuration) throws -> Void = { try $0.removeSpaces(destinations) }
    var next = running
    try change(&next)
    let held: ConfigurationStore.HeldEdit
    do {
      try store.save(next, moving: destinations, in: recovery)
      Issue.record("a save over an edited file was not held")
      return
    } catch let stale as ConfigurationStore.StaleFile {
      held = .init(change: change, destinations: destinations, file: stale.found)
    }

    let kept = try store.keep(held, over: running, recovery: recovery, moveSaved: true)
    #expect(kept.innerGap == 20)
    #expect(kept.spaceOrder == Array(s.prefix(3)))
    #expect(kept.appRules.map(\.space) == [s[0].rawValue])
    #expect(
      kept.shortcuts.map(\.action) == [
        "send-to-space-\(s[0].rawValue)", "focus-space-\(s[0].rawValue)",
      ])
    #expect(try Configuration.parse(Data(contentsOf: url)) == kept)
    #expect(try recovery.load().spaces.map(\.id) == [s[0].rawValue])
  }

  @Test func validationRejectsShortcutsForUnknownSpaces() {
    var config = Configuration.defaults
    config.shortcuts = [.init(action: "focus-space-42", keys: "ctrl+9")]
    #expect(config.validate().map(\.path) == ["shortcuts[0].action"])
  }

  @Test func removingASpaceMovesItsWindowsWithoutOrphans() {
    var model = SpaceModel(names: ["Mail", "Code", "Music"])
    let s = model.spaceOrder
    let a = WindowID(pid: 1, number: 1)
    let b = WindowID(pid: 1, number: 2)
    let c = WindowID(pid: 2, number: 1)
    model.adopt(a, into: s[0])
    model.adopt(b, into: s[1])
    model.adopt(c, into: s[1], floating: true)
    model.focus(c)

    let removed = model.removeSpace(s[1], into: s[0])
    #expect(removed)
    #expect(model.spaceOrder == [s[0], s[2]])
    #expect(model.space(s[0])?.windows == [a, b, c])
    #expect(model.space(s[0])?.floating == [c])
    #expect(model.spaceID(containing: b) == s[0])
    #expect(model.focusedSpace == s[0])

    let toSelf = model.removeSpace(s[0], into: s[0])
    let lastButOne = model.removeSpace(s[2], into: s[0])
    let last = model.removeSpace(s[0], into: s[2])
    #expect(!toSelf && lastButOne && !last)
    #expect(model.spaces.count == 1)
  }

  /// Settings at the ID limit: Add Space fails before anything is written, removing the highest
  /// ID keeps it retired, and an over-limit setup never reaches the file.
  @Test func settingsEditsAtTheLimitFailWithoutTouchingTheFile() throws {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "ballast-\(UUID().uuidString)/config.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    var store = ConfigurationStore(url: url)
    try store.load()
    var config = store.active
    config.nextSpaceID = .max - 1
    let edge = try config.addSpace(named: "Edge")
    #expect(edge.rawValue == UInt64.max - 1)
    try store.save(config)
    let bytes = try Data(contentsOf: url)

    // Add Space, as `Controller.write` runs it: the change throws, nothing is saved.
    var next = store.active
    #expect(throws: SpaceIDsExhausted()) { try next.addSpace() }
    #expect(next == store.active)
    #expect(try Data(contentsOf: url) == bytes)

    // Removing the highest ID never makes it, or anything below it, available again.
    try next.removeSpaces([edge: config.spaceOrder[0]])
    #expect(next.nextSpaceID == .max)
    try store.save(next)
    var after = store.active
    #expect(throws: SpaceIDsExhausted()) { try after.addSpace() }
    #expect(!after.spaceOrder.contains(edge))

    // A refused removal changes nothing.
    let unchanged = after
    #expect(throws: Configuration.SpaceRemovalError.invalidDestination) {
      try after.removeSpaces([after.spaceOrder[0]: edge])
    }
    #expect(after == unchanged)

    // An over-limit setup fails validation with its field; the file keeps its bytes.
    let saved = try Data(contentsOf: url)
    var wide = store.active
    wide.setMapping(
      SetupMapping(assignments: [:]),
      for: DisplaySetup(hasBuiltIn: false, externalCount: DisplaySetup.maxExternals + 1))
    #expect { try store.save(wide) } throws: {
      ($0 as? ConfigurationError)?.issues.map(\.path) == ["setups[0].externals"]
    }
    #expect(try Data(contentsOf: url) == saved)
    #expect(store.active == after)

    // The supported maximum saves.
    var widest = store.active
    widest.setMapping(
      SetupMapping(assignments: [:]),
      for: DisplaySetup(hasBuiltIn: false, externalCount: DisplaySetup.maxExternals))
    try store.save(widest)
    #expect(try Configuration.parse(Data(contentsOf: url)) == widest)
  }

  @Test func cycleFavoritesEditRoundTripAndValidate() throws {
    var config = Configuration.defaults
    #expect(config.cycleLayouts == nil && config.cycleOrder == LayoutName.all)

    config.setCycleFavorite(.floating, false)
    config.moveCycleFavorite(.scrolling, by: .min)
    #expect(config.cycleOrder.first == .scrolling && !config.cycleOrder.contains(.floating))
    #expect(try Configuration.parse(config.encoded()) == config)

    config.moveCycleFavorite(.scrolling, by: .max)
    config.setCycleFavorite(.floating, true)
    #expect(config.cycleOrder.last == .floating)
    config.moveCycleFavorite(.floating, by: -5)
    #expect(config.cycleLayouts == nil, "default order again stores nothing")

    config.cycleLayouts = ["grid"]
    config.setCycleFavorite(.grid, false)
    #expect(config.cycleOrder == [.grid], "the last favorite cannot be dropped")

    for bad in [[], ["grid", "grid"], ["nope"]] {
      config.cycleLayouts = bad
      #expect(!config.validate().isEmpty, "\(bad)")
    }
  }
}
