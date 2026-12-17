import Foundation
import Testing

@testable import BallastCore

private let panel = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982))
private let monitor = DisplayDescriptor(
  id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1512, y: 0, width: 2560, height: 1440))
private let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
private let laptop = DisplaySetup(hasBuiltIn: true, externalCount: 0)

/// Mail, Code, Music on the docked setup with Code saved as Stack; the laptop setup is also saved.
private struct Fixture {
  var model = SpaceModel(names: ["Mail", "Code", "Music"])
  var config: Configuration
  var tracker = SetupTracker()
  var working = WorkingLayouts()
  var code: SpaceID { model.spaceOrder[1] }

  init() {
    let ids = model.spaceOrder
    func entry(_ setup: DisplaySetup, _ layouts: [String]) -> Configuration.SetupEntry {
      .init(
        builtIn: setup.hasBuiltIn, externals: setup.externalCount,
        spaces: ids.indices.map {
          .init(space: ids[$0].rawValue, display: "builtin", layout: layouts[$0])
        })
    }
    config = Configuration(
      spaces: ids.map { .init(id: $0.rawValue, name: "s\($0.rawValue)") },
      setups: [
        entry(docked, ["monocle", "stack", "bsp"]),
        entry(laptop, ["bsp", "track", "grid"]),
      ])
  }

  mutating func displays(_ d: [DisplayDescriptor]) {
    let saved = Dictionary(
      uniqueKeysWithValues: config.setups.compactMap { e in
        config.mapping(for: e.setup).map { (e.setup, $0) }
      })
    tracker.displaysChanged(d, model: model, saved: saved)
    working.sync(setup: tracker.current!.placement.setup)
  }

  var resolvedCode: ResolvedSpace { tracker.current!.resolution.spaces[code]! }
  var codeLayout: LayoutName { working.layout(of: code, resolved: resolvedCode) }
}

@Suite struct WorkingLayoutsTests {
  @Test(arguments: [LayoutName.bsp, .grid])
  func settingsEndsTemporaryLayout(_ first: LayoutName) throws {
    var f = Fixture()
    f.displays([panel, monitor])
    let empty = f.working
    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    let original = f.config
    try f.config.assign(\.layout, .grid, to: f.code, in: laptop)
    f.working.reconcile(from: original, to: f.config)
    #expect(f.codeLayout == .grid)

    for layout in [first, .bsp] {
      let previous = f.config
      try f.config.assign(\.layout, layout, to: f.code, in: docked)
      f.working.reconcile(from: previous, to: f.config)
      let resolution = f.config.resolution(for: docked)
      let resolved = try #require(resolution.spaces[f.code])
      #expect(f.working.layout(of: f.code, resolved: resolved) == layout)
      #expect(f.working.saveCheck(f.code, resolution: resolution, setup: docked) == .nothingUnsaved)
      #expect(f.working == empty)
    }
  }

  @Test func removalForgetsMonocleAndItsReturnLayout() throws {
    var f = Fixture()
    f.displays([panel, monitor])
    let empty = f.working
    f.working.toggleMonocle(f.code, resolved: f.resolvedCode)
    let previous = f.config
    try f.config.removeSpaces([f.code: f.model.spaceOrder[0]])
    f.working.reconcile(from: previous, to: f.config)
    #expect(f.working == empty)
  }

  @Test func temporaryLayoutSurvivesSpaceSwitchButNotUndock() {
    var f = Fixture()
    f.displays([panel, monitor])
    #expect(f.codeLayout == .stack)

    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    #expect(f.codeLayout == .grid)
    #expect(f.working.hasUnsavedChanges(of: f.code, resolved: f.resolvedCode))

    _ = f.model.focusSpace(f.model.spaceOrder[0])  // visit another Space
    f.displays([panel, monitor])
    #expect(f.codeLayout == .grid)

    f.displays([panel])  // undock
    f.displays([panel, monitor])  // redock
    #expect(f.codeLayout == .stack)
    #expect(!f.working.hasUnsavedChanges(of: f.code, resolved: f.resolvedCode))
  }

  @Test func geometryOnlyChangeKeepsTemporaryLayout() {
    var f = Fixture()
    f.displays([panel, monitor])
    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)

    var resized = monitor
    resized.frame = DisplayFrame(x: 1512, y: 0, width: 3840, height: 2160)
    resized.id = 77
    f.displays([panel, resized])
    #expect(f.codeLayout == .grid)
  }

  @Test func explicitSaveSurvivesRedockAndTouchesOnlyThatSpaceAndSetup() {
    var f = Fixture()
    f.displays([panel, monitor])
    let before = f.config
    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    let mail = f.model.spaceOrder[0]
    f.working.set(.track, for: mail, resolved: f.tracker.current!.resolution.spaces[mail]!)
    #expect(f.config == before)  // temporary changes never reach the configuration

    #expect(
      f.working.save(
        f.code, resolution: f.tracker.current!.resolution, setup: docked, into: &f.config))

    f.displays([panel])
    f.displays([panel, monitor])
    #expect(f.codeLayout == .grid)
    #expect(f.config.setups[1] == before.setups[1])  // laptop unchanged
    let ids = f.model.spaceOrder
    let mapping = f.config.mapping(for: docked)!
    #expect(mapping.assignments[ids[0]]?.layout == .monocle)  // other Space unchanged on disk
    #expect(mapping.assignments[ids[2]]?.layout == .bsp)
    #expect(mapping.assignments[f.code]?.layout == .grid)
    // The other Space's temporary choice was discarded by the undock.
    #expect(
      f.working.layout(of: ids[0], resolved: f.tracker.current!.resolution.spaces[ids[0]]!)
        == .monocle)
  }

  @Test func savingAnUnsavedSetupKeepsOtherSpacesWhereTheyWere() {
    var f = Fixture()
    f.config.setups = []
    f.displays([panel, monitor])
    let ids = f.model.spaceOrder
    let roles = ids.map { f.tracker.current!.resolution.spaces[$0]!.role }
    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    f.working.save(
      f.code, resolution: f.tracker.current!.resolution, setup: docked, into: &f.config)
    f.displays([panel, monitor])
    #expect(ids.map { f.tracker.current!.resolution.spaces[$0]!.role } == roles)
    #expect(f.codeLayout == .grid)
    #expect(f.config.setups.count == 1)
  }

  @Test func savingWithNothingUnsavedChangesNothing() {
    var f = Fixture()
    f.displays([panel, monitor])
    let before = f.config
    #expect(
      !f.working.save(
        f.code, resolution: f.tracker.current!.resolution, setup: docked, into: &f.config))
    f.working.set(.stack, for: f.code, resolved: f.resolvedCode)  // same as saved
    #expect(!f.working.hasUnsavedChanges(of: f.code, resolved: f.resolvedCode))
    #expect(f.config == before)
  }

  @Test func relaunchStartsFromSavedLayouts() {
    var f = Fixture()
    f.displays([panel, monitor])
    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    f.working = WorkingLayouts()  // a new process has no working state
    f.displays([panel, monitor])
    #expect(f.codeLayout == .stack)
  }

  @Test func aFallbackPlacementIsNeverSaved() {
    var f = Fixture()
    f.displays([panel, monitor])
    let resolution = SpaceMapper.resolve(
      setup: docked, spaceOrder: f.model.spaceOrder,
      saved: SetupMapping(assignments: [:]))
    let resolved = resolution.spaces[f.code]!
    #expect(resolved.isFallback)
    f.working.set(.grid, for: f.code, resolved: resolved)
    let before = f.config
    let saved = f.working.save(f.code, resolution: resolution, setup: docked, into: &f.config)
    #expect(!saved)
    #expect(f.config == before)
  }

  /// Saved setup, new Space, temporary Grid: the save is blocked until a display is assigned,
  /// including on one display where the shown default was never a saved choice.
  @Test func anUnmappedSpaceNeedsAnExplicitDisplayBeforeItsLayoutSaves() throws {
    var f = Fixture()
    f.displays([panel])
    let added = try f.config.addSpace()
    let placed = try #require(f.config.resolution(for: laptop).spaces[added])
    #expect(placed.isFallback)
    f.working.set(.grid, for: added, resolved: placed)
    let fileBefore = try f.config.encoded()

    let blocked = f.config.resolution(for: laptop)
    #expect(f.working.saveCheck(added, resolution: blocked, setup: laptop) == .needsAssignment)
    #expect(!f.working.save(added, resolution: blocked, setup: laptop, into: &f.config))
    #expect(try f.config.encoded() == fileBefore)  // a blocked save rewrites nothing
    #expect(f.working.hasUnsavedChanges(of: added, resolved: placed))  // still unsaved
    #expect(f.working.layout(of: added, resolved: placed) == .grid)

    f.config.assign(
      SpaceAssignment(role: placed.role, layout: placed.layout), to: added, in: laptop)
    let after = f.config.resolution(for: laptop)
    let assigned = try #require(after.spaces[added])
    #expect(!assigned.isFallback)
    #expect(f.working.hasUnsavedChanges(of: added, resolved: assigned))
    #expect(f.working.save(added, resolution: after, setup: laptop, into: &f.config))
    #expect(!f.working.hasUnsavedChanges(of: added, resolved: assigned))

    let read = try Configuration.parse(f.config.encoded())
    let mapping = try #require(read.mapping(for: laptop))
    #expect(mapping.assignments[added] == SpaceAssignment(role: placed.role, layout: .grid))
    #expect(read.mapping(for: docked) == f.config.mapping(for: docked))  // offline setup untouched
    for other in f.model.spaceOrder {  // other Spaces keep their saved layouts
      #expect(
        mapping.assignments[other] == Fixture().config.mapping(for: laptop)?.assignments[other])
    }
  }

  @Test func nothingUnsavedIsReportedNotSaved() {
    var f = Fixture()
    f.displays([panel, monitor])
    #expect(
      f.working.saveCheck(f.code, resolution: f.tracker.current!.resolution, setup: docked)
        == .nothingUnsaved)
  }

  /// A held save commits later: only the override it saved clears, and only in its setup.
  @Test func aCommittedSaveClearsOnlyTheOverrideItSaved() throws {
    var f = Fixture()
    f.displays([panel, monitor])
    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    let save = try #require(
      f.working.layoutSave(f.code, resolution: f.tracker.current!.resolution, setup: docked))
    #expect(save == .init(space: f.code, setup: docked, layout: .grid))

    f.working.set(.track, for: f.code, resolved: f.resolvedCode)  // a later choice
    var kept = f.config
    try save.apply(to: &kept)
    f.working.reconcile(from: f.config, to: kept, saving: save)
    #expect(f.codeLayout == .track)
    f.working.committed(save)
    #expect(f.codeLayout == .track)

    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    try save.apply(to: &f.config)
    f.working.committed(save)
    #expect(f.config.mapping(for: docked)?.assignments[f.code]?.layout == .grid)
    #expect(f.codeLayout == .stack)  // the override is gone; the tracker still resolves Stack
  }
}

/// The layout keys: direct choices, cycle and toggle Monocle, as the app runs them.
@Suite struct LayoutKeyTests {
  @Test func directMonocleKeepsFocusAndTogglesBackWithoutSaving() {
    var f = Fixture()
    f.displays([panel, monitor])
    let w = (0..<3).map { WindowID(pid: 9, number: $0) }
    for id in w { f.model.adopt(id, into: f.code) }
    f.model.focus(w[1])
    let saved = f.config
    var state = SpaceLayoutState()
    func shown() -> Arrangement {
      state.select(f.codeLayout)
      let input = LayoutInput(
        bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), windows: w)
      return state.arrange(input, focus: f.model.focusTarget)
    }

    f.working.set(.bsp, for: f.code, resolved: f.resolvedCode)
    #expect(shown().tiles.count == 3)
    f.working.set(.monocle, for: f.code, resolved: f.resolvedCode)  // the direct Monocle key
    let monocle = shown()
    #expect(monocle.tiles.map(\.window) == [w[1]], "the focused window, not the first")
    #expect(monocle.raised == w[1])
    #expect(f.model.focusTarget == w[1])

    f.working.toggleMonocle(f.code, resolved: f.resolvedCode)
    #expect(f.codeLayout == .bsp, "back to the layout Monocle was chosen from")
    #expect(shown().tiles.count == 3)
    #expect(f.model.focusTarget == w[1])
    f.working.toggleMonocle(f.code, resolved: f.resolvedCode)
    #expect(f.codeLayout == .monocle)
    f.working.toggleMonocle(f.code, resolved: f.resolvedCode)
    #expect(f.codeLayout == .bsp)
    #expect(f.config == saved, "layout keys never write the configuration")
  }

  @Test func toggleLeavesASavedMonocleForStack() {
    var f = Fixture()
    f.displays([panel, monitor])
    let mail = f.model.spaceOrder[0]
    let resolved = f.tracker.current!.resolution.spaces[mail]!
    #expect(resolved.layout == .monocle)
    f.working.toggleMonocle(mail, resolved: resolved)
    #expect(f.working.layout(of: mail, resolved: resolved) == .stack)
    f.working.toggleMonocle(mail, resolved: resolved)
    #expect(f.working.layout(of: mail, resolved: resolved) == .monocle)
    #expect(!f.working.hasUnsavedChanges(of: mail, resolved: resolved))
  }

  @Test func cycleVisitsEveryLayoutOnceAndWraps() {
    var f = Fixture()
    f.displays([panel, monitor])
    var seen: [LayoutName] = []
    for _ in LayoutName.all {
      f.working.cycle(f.code, resolved: f.resolvedCode)
      seen.append(f.codeLayout)
    }
    #expect(Set(seen) == Set(LayoutName.all))
    #expect(seen.last == .stack, "the saved layout comes round again")
    #expect(!f.working.hasUnsavedChanges(of: f.code, resolved: f.resolvedCode))
  }

  @Test func cycleFollowsFavoriteOrderAndRestartsAfterADirectChoice() {
    var f = Fixture()
    f.displays([panel, monitor])
    let order: [LayoutName] = [.grid, .stack, .scrolling]
    var seen: [LayoutName] = []
    for _ in 0..<4 {
      f.working.cycle(f.code, resolved: f.resolvedCode, among: order)
      seen.append(f.codeLayout)
    }
    #expect(seen == [.scrolling, .grid, .stack, .scrolling])
    f.working.set(.monocle, for: f.code, resolved: f.resolvedCode)  // a direct, non-favorite choice
    #expect(f.codeLayout == .monocle)
    f.working.cycle(f.code, resolved: f.resolvedCode, among: order)
    #expect(f.codeLayout == .grid)
  }

  @Test func anUndockForgetsWhereMonocleCameFrom() {
    var f = Fixture()
    f.displays([panel, monitor])
    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    f.working.toggleMonocle(f.code, resolved: f.resolvedCode)
    f.displays([panel])
    f.displays([panel, monitor])
    #expect(f.codeLayout == .stack)
    f.working.toggleMonocle(f.code, resolved: f.resolvedCode)
    f.working.toggleMonocle(f.code, resolved: f.resolvedCode)
    #expect(f.codeLayout == .stack)
  }
}

@Suite struct ExpiredLayoutActionTests {
  @Test func expiredRestoreLeavesPendingBSPSavable() throws {
    var f = Fixture()
    f.displays([panel, monitor])
    f.working.set(.bsp, for: f.code, resolved: f.resolvedCode)
    let now = ContinuousClock.now
    var gate = ActionAgeGate()
    var reports = 0
    func report(_: String) { reports += 1 }
    func delayed(_ action: () -> Void) {
      gate.run(queuedAt: now - .milliseconds(1001), now: now, report: report, action)
      #expect(f.codeLayout == .bsp)
    }
    delayed { f.working.restore() }
    delayed { f.working.set(.grid, for: f.code, resolved: f.resolvedCode) }
    delayed { f.working.cycle(f.code, resolved: f.resolvedCode) }
    delayed { f.working.toggleMonocle(f.code, resolved: f.resolvedCode) }
    #expect(reports == 1)

    let resolution = try #require(f.tracker.current?.resolution)
    let save = try #require(f.working.layoutSave(f.code, resolution: resolution, setup: docked))
    var saved = f.config
    try save.apply(to: &saved)
    #expect(saved.resolution(for: docked).spaces[f.code]?.layout == .bsp)

    gate.run(queuedAt: now, now: now, report: report) { f.working.restore() }
    #expect(f.codeLayout == .stack)
    f.working.set(.grid, for: f.code, resolved: f.resolvedCode)
    #expect(f.working.saveCheck(f.code, resolution: resolution, setup: docked) == .ready)
    #expect(reports == 1)
  }
}
