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
      setup: docked, spaceOrder: f.model.spaceOrder, focused: nil,
      saved: SetupMapping(assignments: [:]))
    let resolved = resolution.spaces[f.code]!
    #expect(resolved.isFallback)
    f.working.set(.grid, for: f.code, resolved: resolved)
    let before = f.config
    let saved = f.working.save(f.code, resolution: resolution, setup: docked, into: &f.config)
    #expect(!saved)
    #expect(f.config == before)
  }
}
