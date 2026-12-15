import Foundation
import Testing

@testable import BallastCore

private let panel = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982))
private let monitor = DisplayDescriptor(
  id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1512, y: 0, width: 2560, height: 1440))

/// The configuration epic end to end: one file, written only by an explicit save.
@Suite struct ConfigurationEpicTests {
  @Test func onlyAnExplicitSaveWritesTheConfigurationFile() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID().uuidString)")
    var store = ConfigurationStore(url: dir.appending(path: "config.json"))
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))

    // First run: usable defaults, no setup step.
    try store.load()
    #expect(store.active == .defaults)
    #expect(store.active.validate().isEmpty)
    #expect(!store.active.shortcuts.isEmpty)
    let firstRun = try Data(contentsOf: store.url)

    // Dock, change a layout temporarily, record recovery state, undock, redock.
    let model = SpaceModel(names: store.active.spaces.map(\.name))
    var tracker = SetupTracker()
    var working = WorkingLayouts()
    func displays(_ d: [DisplayDescriptor]) {
      tracker.displaysChanged(d, model: model, saved: store.active.mappings)
      working.sync(setup: tracker.current!.placement.setup)
    }
    let code = model.spaceOrder[1]
    displays([panel, monitor])
    working.set(.grid, for: code, resolved: tracker.current!.resolution.spaces[code]!)
    var state = RecoveryState()
    state.spaces = [.init(id: code.rawValue, windows: [WindowKey(pid: 1, started: 1, number: 7)])]
    try recovery.save(state)
    displays([panel])
    displays([panel, monitor])
    #expect(try Data(contentsOf: store.url) == firstRun)

    // Save to This Setup writes just that Space into just the live setup.
    working.set(.grid, for: code, resolved: tracker.current!.resolution.spaces[code]!)
    let docked = tracker.current!.placement.setup
    var next = store.active
    #expect(
      working.save(code, resolution: next.resolution(for: docked), setup: docked, into: &next))
    try store.save(next)
    let saved = try Configuration.parse(Data(contentsOf: store.url))
    #expect(saved.setups.map(\.setup) == [docked])
    #expect(saved.mapping(for: docked)?.assignments[code]?.layout == .grid)
    #expect(saved.spaces == Configuration.defaults.spaces)

    // Runtime and recovery data never reach the user's file.
    let keys = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as! [String: Any]
    let allowed = [
      "version", "spaces", "setups", "shortcuts", "appRules", "innerGap", "outerGap",
      "borderColor", "borderWidth", "windowSnapshots", "barPlacement", "barAutoHide",
      "barAnimation", "barTint", "barTintColor", "layouts",
    ]
    #expect(Set(keys.keys).isSubset(of: allowed))
    #expect(try recovery.load() == state)
  }
}
