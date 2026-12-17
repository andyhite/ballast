import BallastCore
import Testing

// Displays. Externals are ordered left to right, so in the two-external shape the left
// monitor (21) is external(1) even though it is reported second.
private let builtInPanel = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982))
private let rightMonitor = DisplayDescriptor(
  id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1512, y: 0, width: 2560, height: 1440))
private let leftMonitor = DisplayDescriptor(
  id: 21, isBuiltIn: false, frame: DisplayFrame(x: -2560, y: 0, width: 2560, height: 1440))

/// One display shape: the snapshot macOS reports, which handle fills each role, and the
/// saved role and layout of each of the five Spaces (by index).
private struct Shape: Sendable {
  let name: String
  let setup: DisplaySetup
  let snapshot: [DisplayDescriptor]
  let displays: [ScreenRole: UInt32]
  let roles: [ScreenRole]
  let layouts: [String]

  func saved(_ s: [SpaceID]) -> SetupMapping {
    SetupMapping(
      assignments: Dictionary(
        uniqueKeysWithValues: s.indices.map {
          (s[$0], SpaceAssignment(role: roles[$0], layout: LayoutName(layouts[$0])))
        }))
  }
}

private let shapes: [Shape] = [
  Shape(
    name: "laptop", setup: DisplaySetup(hasBuiltIn: true, externalCount: 0),
    snapshot: [builtInPanel], displays: [.builtIn: 1],
    roles: [.builtIn, .builtIn, .builtIn, .builtIn, .builtIn],
    layouts: ["stack", "bsp", "monocle", "stack", "grid"]),
  Shape(
    name: "docked", setup: DisplaySetup(hasBuiltIn: true, externalCount: 1),
    snapshot: [rightMonitor, builtInPanel], displays: [.builtIn: 1, .external(1): 20],
    roles: [.builtIn, .external(1), .external(1), .builtIn, .external(1)],
    layouts: ["bsp", "stack", "monocle", "stack", "grid"]),
  Shape(
    name: "desk", setup: DisplaySetup(hasBuiltIn: false, externalCount: 1),
    snapshot: [rightMonitor], displays: [.external(1): 20],
    roles: [.external(1), .external(1), .external(1), .external(1), .external(1)],
    layouts: ["grid", "bsp", "stack", "monocle", "stack"]),
  Shape(
    name: "two externals", setup: DisplaySetup(hasBuiltIn: false, externalCount: 2),
    snapshot: [rightMonitor, leftMonitor], displays: [.external(1): 21, .external(2): 20],
    roles: [.external(1), .external(2), .external(2), .external(1), .external(2)],
    layouts: ["stack", "grid", "stack", "bsp", "monocle"]),
]

struct Transition: Sendable, CustomTestStringConvertible {
  let from: Int
  let to: Int
  var testDescription: String { "\(shapes[from].name) -> \(shapes[to].name)" }
}

private let transitions: [Transition] = shapes.indices.flatMap { a in
  shapes.indices.filter { $0 != a }.map { Transition(from: a, to: $0) }
}

private func w(_ pid: Int32, _ number: Int) -> WindowID { WindowID(pid: pid, number: number) }

/// Mail holds two windows of one app plus another app; Code holds a float; Empty is empty.
private func makeModel() -> SpaceModel {
  var m = SpaceModel(names: ["Mail", "Code", "Empty", "Music", "Notes"])
  let s = m.spaceOrder
  m.adopt(w(100, 1), into: s[0])
  m.adopt(w(100, 2), into: s[0])
  m.adopt(w(200, 1), into: s[0])
  m.adopt(w(300, 1), into: s[1], floating: true)
  m.adopt(w(400, 1), into: s[1])
  m.adopt(w(500, 1), into: s[3])
  m.adopt(w(600, 1), into: s[4])
  m.focus(w(200, 1))
  return m
}

/// The saved form users keep: one validated configuration read back from its JSON. Setups hold
/// only a role and layout per Space; Space order, shortcuts and app rules stay global.
private func configuredMappings(_ model: SpaceModel) throws -> [DisplaySetup: SetupMapping] {
  let s = model.spaceOrder
  var config = Configuration(
    spaces: model.spaces.map { .init(id: $0.id.rawValue, name: $0.name) },
    shortcuts: [.init(action: "focus-space-1", keys: "ctrl+1")],
    appRules: [.init(bundleID: "com.apple.mail", space: s[0].rawValue, policy: .tile)])
  for shape in shapes { config.setMapping(shape.saved(s), for: shape.setup) }
  let read = try Configuration.parse(config.encoded())
  #expect(read == config)
  #expect(read.spaceOrder == s)
  var saved: [DisplaySetup: SetupMapping] = [:]
  for shape in shapes {
    saved[shape.setup] = read.mapping(for: shape.setup)
    #expect(saved[shape.setup] == shape.saved(s), "\(shape.name)")
  }
  return saved
}

private let startWindows: [[WindowID]] = [
  [w(100, 1), w(100, 2), w(200, 1)], [w(300, 1), w(400, 1)], [], [w(500, 1)], [w(600, 1)],
]
/// After moving 100/2 to the front of Notes and the float 300/1 to Music.
private let movedWindows: [[WindowID]] = [
  [w(100, 1), w(200, 1)], [w(400, 1)], [], [w(500, 1), w(300, 1)], [w(100, 2), w(600, 1)],
]

/// Asserts the arrangement and the model after arriving in `shape`.
private func expectArranged(
  _ tracker: SetupTracker, _ model: SpaceModel, _ s: [SpaceID], _ shape: Shape,
  windows: [[WindowID]], floatIn: Int, focus: WindowID
) {
  // Membership, order, floats and focus: exactly as expected, nothing duplicated or added.
  #expect(model.spaceOrder == s)
  #expect(model.spaces.map(\.windows) == windows)
  #expect(model.spaces.map(\.floating) == s.indices.map { $0 == floatIn ? [w(300, 1)] : [] })
  let all = windows.flatMap { $0 }
  #expect(Set(all).count == all.count)
  #expect(model.focusTarget == focus)

  guard let arrangement = tracker.current else {
    Issue.record("no arrangement for \(shape.name)")
    return
  }
  #expect(arrangement.placement.setup == shape.setup)
  #expect(arrangement.placement.displays == shape.displays)

  // Every Space exactly once, on its saved role, display and layout. No temporary Spaces.
  let resolution = arrangement.resolution
  #expect(Set(resolution.spaces.keys) == Set(s))
  for (i, id) in s.enumerated() {
    #expect(
      resolution.spaces[id]
        == ResolvedSpace(
          role: shape.roles[i], layout: LayoutName(shape.layouts[i]), isFallback: false),
      "\(shape.name) Space \(i)")
    #expect(
      arrangement.display(of: id) == shape.displays[shape.roles[i]], "\(shape.name) Space \(i)")
  }

  // Each window targets the display of the Space it is in now, not an earlier placement.
  for (i, group) in windows.enumerated() {
    for window in group {
      #expect(model.spaceID(containing: window) == s[i])
      #expect(
        model.spaceID(containing: window).flatMap(arrangement.display(of:))
          == shape.displays[shape.roles[i]])
    }
  }

  // One Space shown per display; the focused Space is shown; the rest stay inactive.
  #expect(Set(resolution.visible.keys) == Set(shape.setup.roles))
  for (role, id) in resolution.visible { #expect(resolution.spaces[id]?.role == role) }
  #expect(Set(resolution.visible.values).count == resolution.visible.count)
  let focusedIndex = s.firstIndex(of: model.focusedSpace)!
  #expect(resolution.visible[shape.roles[focusedIndex]] == model.focusedSpace)
  #expect(resolution.visible.count < s.count)
}

@Suite struct SetupTransitionTests {
  @Test func redockingRestoresTheLastMenuChoiceEvenAfterATransientLaptopSnapshot() throws {
    let model = makeModel()
    let s = model.spaceOrder
    let saved = try configuredMappings(model)
    var tracker = SetupTracker()
    tracker.displaysChanged(shapes[1].snapshot, model: model, saved: saved)
    for choice in [s[2], s[4]] {
      tracker.show(choice)
      if choice == s[4] { tracker.displaysChanged([], model: model, saved: saved) }
      tracker.displaysChanged(shapes[0].snapshot, model: model, saved: saved)
      #expect(tracker.visible == [.builtIn: s[0]])
      tracker.displaysChanged(shapes[1].snapshot, model: model, saved: saved)
      #expect(tracker.visible == [.builtIn: s[0], .external(1): choice])
    }

    var fresh = SetupTracker()
    fresh.displaysChanged(shapes[1].snapshot, model: model, saved: saved)
    #expect(fresh.visible[.external(1)] == s[1])
  }

  @Test func focusWinsWithoutOverwritingAnotherSetupsChoiceForTheSameRole() throws {
    var model = makeModel()
    let s = model.spaceOrder
    var saved = try configuredMappings(model)
    var tracker = SetupTracker()
    func arrive(_ shape: Shape) {
      tracker.displaysChanged(shape.snapshot, model: model, saved: saved)
    }
    let docked = shapes[1]
    arrive(docked)
    tracker.show(s[3])
    arrive(shapes[0])
    model.focusSpace(s[4])
    arrive(docked)
    #expect(tracker.visible == [.builtIn: s[3], .external(1): s[4]])

    // Clamshell uses external(1) too, but its choice belongs only to that setup.
    model.focusSpace(s[1])
    arrive(shapes[2])
    #expect(tracker.visible == [.external(1): s[1]])
    model.focusSpace(s[0])
    arrive(docked)
    #expect(tracker.visible == [.builtIn: s[0], .external(1): s[4]])

    arrive(shapes[0])
    saved[docked.setup]?.assignments[s[4]]?.role = .builtIn
    arrive(docked)
    #expect(tracker.visible == [.builtIn: s[0], .external(1): s[1]])
  }

  @Test func deletionDuringSleepClearsTheChoiceEvenIfTheFileIsRestoredBeforeWake() {
    let model = SpaceModel(configuration: .defaults)
    let s = model.spaceOrder
    var tracker = SetupTracker()
    tracker.displaysChanged(shapes[1].snapshot, model: model, saved: [:])
    tracker.show(s[3])
    var edited = model
    edited.removeSpace(s[3], into: s[0])
    tracker.displaysChanged([], model: edited, saved: [:])
    #expect(tracker.visible[.external(1)] == nil)
    tracker.displaysChanged(shapes[1].snapshot, model: model, saved: [:])
    #expect(tracker.visible[.external(1)] == s[1])
  }

  @Test(arguments: [false, true])
  func removingTheRememberedSpaceWhileUndockedForgetsIt(restoreFile: Bool) throws {
    var config = Configuration.defaults
    let s = config.spaceOrder
    var model = SpaceModel(configuration: config)
    var tracker = SetupTracker()
    tracker.displaysChanged(shapes[1].snapshot, model: model, saved: config.mappings)
    tracker.show(s[3])
    tracker.displaysChanged(shapes[0].snapshot, model: model, saved: config.mappings)
    try config.removeSpace(s[3], into: s[0])
    model.reconcile(with: config)
    tracker.displaysChanged(shapes[0].snapshot, model: model, saved: config.mappings)
    // Restoring an older file must not resurrect the deleted Space's menu selection.
    if restoreFile {
      config = .defaults
      model.reconcile(with: config)
    }
    tracker.displaysChanged(shapes[1].snapshot, model: model, saved: config.mappings)
    #expect(tracker.visible == [.builtIn: s[0], .external(1): s[1]])
  }

  @Test func undockingMovesTheDisplayAssignmentButKeepsTheStack() throws {
    var model = makeModel()
    let code = model.spaceOrder[1]
    let first = w(400, 1)
    let second = w(100, 2)
    model.move(second, to: code)
    model.group(second, with: first)
    model.focus(first)
    let saved = try configuredMappings(model)
    var session = SpaceSession(model: model)
    for shape in [shapes[1], shapes[0], shapes[1]] {
      session.setup.displaysChanged(shape.snapshot, model: session.model, saved: saved)
      #expect(session.setup.current?.display(of: code) == shape.displays[shape.roles[1]])
      #expect(session.model == model)
      let space = try #require(session.model.space(code))
      #expect(space.windows == [w(300, 1), first, second])
      #expect(space.stackGroups.map(\.members) == [[first, second]])
      #expect(space.stackGroups.first?.active == first)
    }
  }

  @Test func coversAllTwelveDirectedTransitions() {
    #expect(transitions.count == 12)
    #expect(Set(transitions.map(\.testDescription)).count == 12)
  }

  @Test(arguments: transitions)
  func roundTripKeepsGroupsAndTheMoveOnTheOtherSetupWins(_ t: Transition) throws {
    let a = shapes[t.from]
    let b = shapes[t.to]
    var model = makeModel()
    let s = model.spaceOrder
    let saved = try configuredMappings(model)
    var tracker = SetupTracker()
    func notify(_ snapshot: [DisplayDescriptor]) -> Bool {
      tracker.displaysChanged(snapshot, model: model, saved: saved)
    }

    #expect(notify(a.snapshot))
    expectArranged(tracker, model, s, a, windows: startWindows, floatIn: 1, focus: w(200, 1))

    // Focus a window on a display B lacks, when A has one.
    let departing = s.indices.first {
      !b.setup.roles.contains(a.roles[$0]) && !startWindows[$0].isEmpty
    }
    if let i = departing { model.focus(startWindows[i].last!) }
    let focus = departing.map { startWindows[$0].last! } ?? w(200, 1)

    #expect(notify(b.snapshot))
    expectArranged(tracker, model, s, b, windows: startWindows, floatIn: 1, focus: focus)

    // Repeated and reordered identical notifications change nothing.
    let arrived = tracker.current
    #expect(!notify(b.snapshot))
    #expect(!notify(b.snapshot.reversed()))
    #expect(tracker.current == arrived)

    // Change groups on B: a manual move must win when A returns.
    model.move(w(100, 2), to: s[4], at: 0)
    model.move(w(300, 1), to: s[3])
    model.focus(w(100, 2))

    #expect(notify(a.snapshot))
    expectArranged(tracker, model, s, a, windows: movedWindows, floatIn: 3, focus: w(100, 2))
    #expect(!notify(a.snapshot))
  }

  @Test func clamshellIntermediateSnapshotKeepsTheLastArrangement() throws {
    let docked = shapes[1]
    let desk = shapes[2]
    var model = makeModel()
    let s = model.spaceOrder
    let saved = try configuredMappings(model)
    var tracker = SetupTracker()
    func notify(_ snapshot: [DisplayDescriptor]) -> Bool {
      tracker.displaysChanged(snapshot, model: model, saved: saved)
    }

    #expect(notify(docked.snapshot))
    // Music is on the built-in display, which is about to close.
    model.focus(w(500, 1))

    // Closing the lid reports no active display before the external comes back alone.
    let beforeLid = tracker.current
    #expect(!notify([]))
    #expect(tracker.current == beforeLid)

    #expect(notify(desk.snapshot))
    expectArranged(tracker, model, s, desk, windows: startWindows, floatIn: 1, focus: w(500, 1))
    #expect(!notify(desk.snapshot))
  }

  @Test func displayEpochSettlesUntilTheLatestEventIsApplied() {
    let e = DisplayEpoch()
    #expect(e.issued == 0 && !e.settling && !e.stale(since: 0))

    let a = e.issue()
    #expect(a == 1 && e.settling)
    // A pass sampling the new generation inside the gap is still stale.
    #expect(e.stale(since: e.issued))

    let b = e.issue()
    e.apply(a)  // delayed apply of A must not clear B
    #expect(e.settling && e.stale(since: b))
    e.apply(b)
    #expect(!e.settling && !e.stale(since: b))
  }

  @Test func delayedApplyCannotReopenASettledEpoch() {
    let epoch = DisplayEpoch()
    let a = epoch.issue()
    let b = epoch.issue()
    epoch.apply(b)
    epoch.apply(a)
    #expect(!epoch.settling)
    #expect(!epoch.stale(since: b))
    #expect(epoch.stale(since: a))
  }

  @Test func displayEpochStalesInterruptedPassesAndSleepResumeTokens() {
    let e = DisplayEpoch()
    e.apply(e.issue())
    let running = e.issued
    #expect(!e.stale(since: running))

    let sleep = e.issue()
    let resume = e.issue()
    e.apply(sleep)
    #expect(e.stale(since: running) && e.stale(since: sleep) && e.stale(since: resume))
    e.apply(resume)
    #expect(e.stale(since: running) && e.stale(since: sleep) && !e.stale(since: resume))
  }
}
