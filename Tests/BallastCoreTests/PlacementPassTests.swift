import ApplicationServices
import BallastCore
import CoreGraphics
import Testing

// The pure half of a display change: SetupTracker picks the arrangement, PlacementPlan says
// what one pass hides, shows and tiles where, Concealer.repark re-hides what the old screens
// left showing, FocusRestore decides whether focus comes back.

private func display(_ id: UInt32, builtIn: Bool, x: Double) -> DisplayDescriptor {
  DisplayDescriptor(
    id: id, isBuiltIn: builtIn, frame: DisplayFrame(x: x, y: 0, width: 1000, height: 800))
}

/// A screen in Accessibility coordinates (y down from the primary's top).
private func screen(_ id: UInt32, x: CGFloat) -> ScreenArea {
  let cocoa = CGRect(x: x, y: -800, width: 1000, height: 800)
  return ScreenArea(id: id, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let laptop = display(1, builtIn: true, x: 0)
private let monitorA = display(20, builtIn: false, x: 1000)
private let monitorB = display(21, builtIn: false, x: 2000)
private let screens: [UInt32: ScreenArea] = [
  1: screen(1, x: 0), 20: screen(20, x: 1000), 21: screen(21, x: 2000),
]

private struct Setup {
  let name: String
  let displays: [DisplayDescriptor]
  var screens: [ScreenArea] { displays.map { PlacementPassTests.screenFor($0.id) } }
}

private let laptopOnly = Setup(name: "laptop", displays: [laptop])
private let docked = Setup(name: "docked", displays: [laptop, monitorA])
private let clamshell = Setup(name: "clamshell", displays: [monitorA])
private let twoExternals = Setup(name: "two externals", displays: [monitorA, monitorB])

private func w(_ pid: Int32, _ n: Int) -> WindowID { WindowID(pid: pid, number: n) }

/// Four Spaces with saved Stack and Floating assignments for each of the four setups.
private func makeConfig() -> Configuration {
  var config = Configuration(spaces: (1...4).map { .init(id: UInt64($0), name: "Space \($0)") })
  let s = config.spaceOrder
  func save(_ setup: DisplaySetup, _ roles: [ScreenRole]) {
    config.setMapping(
      SetupMapping(
        assignments: Dictionary(
          uniqueKeysWithValues: s.indices.map {
            (
              s[$0],
              SpaceAssignment(role: roles[$0], layout: $0.isMultiple(of: 2) ? .stack : .floating)
            )
          })), for: setup)
  }
  save(DisplaySetup(hasBuiltIn: true, externalCount: 0), [.builtIn, .builtIn, .builtIn, .builtIn])
  save(
    DisplaySetup(hasBuiltIn: true, externalCount: 1),
    [.external(1), .builtIn, .external(1), .builtIn])
  save(
    DisplaySetup(hasBuiltIn: false, externalCount: 1),
    [.external(1), .external(1), .external(1), .external(1)])
  save(
    DisplaySetup(hasBuiltIn: false, externalCount: 2),
    [.external(1), .external(2), .external(2), .external(1)])
  return config
}

private func makeModel(_ config: Configuration) -> SpaceModel {
  var model = SpaceModel(configuration: config)
  let s = model.spaceOrder
  model.adopt(w(10, 1), into: s[0])
  model.adopt(w(10, 2), into: s[0])
  model.adopt(w(20, 1), into: s[1])
  model.adopt(w(30, 1), into: s[2], floating: true)
  model.adopt(w(40, 1), into: s[3])
  model.focus(w(10, 1))
  return model
}

/// Every window is shown on its Space's display or hidden, exactly once; every display shows
/// one Space with its saved layout; no Space is added.
private func expectPlaced(
  _ plan: PlacementPlan, _ tracker: SetupTracker, _ model: SpaceModel, _ config: Configuration,
  _ setup: Setup, concealed: Set<WindowID> = []
) {
  let arrangement = tracker.current!
  #expect(model.spaceOrder == config.spaceOrder, "\(setup.name)")
  #expect(plan.targets.count == setup.displays.count, "\(setup.name)")
  #expect(Set(plan.targets.map(\.screen.id)) == Set(setup.displays.map(\.id)), "\(setup.name)")
  let saved = config.mapping(for: arrangement.placement.setup)!
  for target in plan.targets {
    #expect(target.layout == saved.assignments[target.space]?.layout, "\(setup.name)")
    #expect(arrangement.display(of: target.space) == target.screen.id, "\(setup.name)")
  }
  let shown = plan.targets.flatMap { model.space($0.space)!.windows }
  let hidden = plan.conceal + concealed.filter { !plan.reveal.contains($0) }
  let all = model.spaces.flatMap(\.windows)
  #expect((shown + hidden).sorted(by: order) == all.sorted(by: order), "\(setup.name)")
  #expect(Set(shown).isDisjoint(with: plan.conceal), "\(setup.name)")
  #expect(Set(plan.reveal).isSubset(of: concealed), "\(setup.name)")
  // The focused Space is shown on its display.
  #expect(plan.targets.contains { $0.space == model.focusedSpace }, "\(setup.name)")
}

private func order(_ a: WindowID, _ b: WindowID) -> Bool { (a.pid, a.number) < (b.pid, b.number) }

@Suite struct PlacementPassTests {
  static func screenFor(_ id: UInt32) -> ScreenArea { screens[id]! }

  @Test func dockMoveUndockRedockThroughSleepAndLidAcrossAllFourSetups() throws {
    let config = makeConfig()
    var model = makeModel(config)
    let s = model.spaceOrder
    var tracker = SetupTracker()
    var concealed: Set<WindowID> = []

    func arrive(_ setup: Setup, changes: Bool = true) throws -> PlacementPlan {
      #expect(notify(&tracker, setup.displays, model: model, saved: config.mappings) == changes)
      let plan = try #require(
        PlacementPlan(
          model: model, arrangement: tracker.current!, visible: tracker.visible,
          screens: setup.screens, concealed: concealed))
      expectPlaced(plan, tracker, model, config, setup, concealed: concealed)
      concealed.subtract(plan.reveal)
      concealed.formUnion(plan.conceal)
      return plan
    }
    /// A lid closing or the Mac sleeping: no active display, no screens.
    func zeroScreens() {
      let before = tracker
      #expect(!notify(&tracker, [], model: model, saved: config.mappings))
      #expect(tracker == before)
      #expect(
        PlacementPlan(
          model: model, arrangement: tracker.current!, visible: tracker.visible, screens: [],
          concealed: concealed) == nil)
    }

    for _ in 0..<2 {
      _ = try arrive(laptopOnly)
      // Dock: Space 1 goes to the monitor, Space 2 shows on the laptop.
      var plan = try arrive(docked)
      #expect(Set(plan.targets.map(\.space)) == [s[0], s[1]])
      #expect(plan.targets.first { $0.space == s[1] }?.layout == .floating)
      // Move a window while docked: it now belongs to Space 4.
      model.move(w(10, 2), to: s[3])
      // Undock with the lid closing first: a zero-screen interval writes nothing.
      zeroScreens()
      _ = try arrive(clamshell)
      // Sleep and wake on the same displays: nothing changes.
      zeroScreens()
      _ = try arrive(clamshell, changes: false)
      _ = try arrive(twoExternals)
      // Redock: the moved window stays in Space 4, shown with its Space only.
      plan = try arrive(docked)
      #expect(model.spaceID(containing: w(10, 2)) == s[3])
      #expect(model.space(s[3])!.windows == [w(40, 1), w(10, 2)])
      model.move(w(10, 2), to: s[0], at: 1)
    }
    #expect(model.spaces.count == 4)
  }

  /// Only a Space switch narrows its pass. A display change still reads and places every
  /// shown Space, and moves no window between Spaces.
  @Test func dockingStillPlacesEveryShownSpaceWithMembershipAndOrderUnchanged() throws {
    let config = makeConfig()
    let model = makeModel(config)
    var session = SpaceSession(model: model)
    let ids = model.spaces.flatMap(\.windows)
    let client = ScriptedClient(
      Dictionary(
        uniqueKeysWithValues: ids.map { ($0, CGRect(x: 100, y: 40, width: 400, height: 300)) }))
    var read: Set<WindowID> = []
    client.onRead = { read.insert($0) }
    let desktop = TestDesktop(client, screens: laptopOnly.screens)
    for setup in [laptopOnly, docked, laptopOnly, docked] {
      desktop.screens = setup.screens
      session.setup.displaysChanged(setup.displays, model: session.model, saved: config.mappings)
      _ = try session.showShown(desktop: desktop).get()
      read = []
      try tileShown(nil, &session, desktop)
      let shown = Set(session.setup.visible.values)
      #expect(shown.count == setup.displays.count, "\(setup.name)")
      let members = Set(shown.flatMap { session.model.space($0)?.windows ?? [] })
      #expect(!members.isEmpty && members.isSubset(of: read), "\(setup.name)")
      #expect(session.model.spaceOrder == model.spaceOrder, "\(setup.name)")
      #expect(session.model.spaces.map(\.windows) == model.spaces.map(\.windows), "\(setup.name)")
    }
  }

  @Test func aWindowOpenedOrClosedMidTransitionIsCountedOnce() throws {
    let config = makeConfig()
    var model = makeModel(config)
    var windows = WindowTracker()
    _ = windows.reconcile(pid: 10, listed: [w(10, 1), w(10, 2)], alive: nil)
    var tracker = SetupTracker()
    tracker.displaysChanged(docked.displays, model: model, saved: config.mappings)

    // The lid closes; while no screens exist an app opens one window and closes another,
    // and the notifications arrive twice.
    tracker.displaysChanged([], model: model, saved: config.mappings)
    let alive: Set<WindowID> = [w(10, 1), w(10, 3)]
    for _ in 0..<3 {
      var recovery = Recovery()
      var session = SpaceSession(model: model)
      session.apply(
        windows.reconcile(pid: 10, listed: [w(10, 1), w(10, 3)], alive: alive),
        decisions: [:], fixed: [], recovery: &recovery, key: { _ in nil })
      model = session.model
    }
    tracker.displaysChanged(clamshell.displays, model: model, saved: config.mappings)

    let all = model.spaces.flatMap(\.windows)
    #expect(all.filter { $0 == w(10, 3) }.count == 1)
    #expect(!all.contains(w(10, 2)))
    #expect(Set(all).count == all.count)
    let plan = try #require(
      PlacementPlan(
        model: model, arrangement: tracker.current!, visible: tracker.visible,
        screens: clamshell.screens, concealed: []))
    let shown = plan.targets.flatMap { model.space($0.space)!.windows }
    #expect((shown + plan.conceal).filter { $0 == w(10, 3) }.count == 1)
  }

  @Test func repeatedNotificationsKeepTheMenuChoiceAndChangeNothing() {
    let config = makeConfig()
    let model = makeModel(config)
    let s = model.spaceOrder
    var tracker = SetupTracker()
    #expect(notify(&tracker, docked.displays, model: model, saved: config.mappings))
    // Space 3 shares the monitor with Space 1; show it from the menu.
    let showed = tracker.show(s[2])
    #expect(showed)
    #expect(tracker.visible[.external(1)] == s[2])
    #expect(!notify(&tracker, docked.displays, model: model, saved: config.mappings))
    #expect(
      !notify(&tracker, docked.displays.reversed(), model: model, saved: config.mappings))
    #expect(tracker.visible[.external(1)] == s[2])
    #expect(tracker.visible[.builtIn] == s[1])
  }

  @Test func savingANewAssignmentRearrangesWithoutNewDisplays() {
    var config = makeConfig()
    let model = makeModel(config)
    let s = model.spaceOrder
    var tracker = SetupTracker()
    tracker.displaysChanged(docked.displays, model: model, saved: config.mappings)
    config.assign(
      SpaceAssignment(role: .external(1), layout: .floating), to: s[1],
      in: DisplaySetup(hasBuiltIn: true, externalCount: 1))
    #expect(notify(&tracker, docked.displays, model: model, saved: config.mappings))
    #expect(tracker.current?.resolution.spaces[s[1]]?.role == .external(1))
  }

  @Test func screensThatHaveNotCaughtUpWriteNothing() {
    let config = makeConfig()
    let model = makeModel(config)
    var tracker = SetupTracker()
    tracker.displaysChanged(docked.displays, model: model, saved: config.mappings)
    // NSScreen still lists only the laptop: the monitor's Spaces have nowhere to go yet.
    #expect(
      PlacementPlan(
        model: model, arrangement: tracker.current!, visible: tracker.visible,
        screens: laptopOnly.screens, concealed: []) == nil)
  }

  @Test func reconcileResamplesOnlyWhileScreensAreMissing() throws {
    let config = makeConfig()
    var session = SpaceSession(model: makeModel(config))
    let change = PlacementChange()
    #expect(change.retry(arrangement: session.setup.current, plan: nil) == .none)
    session.setup.displaysChanged(docked.displays, model: session.model, saved: config.mappings)
    let previous = DisplaySnapshot(displays: docked.displays, screens: laptopOnly.screens)
    let missing = session.plan(screens: previous.screens)
    #expect(change.retry(arrangement: session.setup.current, plan: missing) == .snapshot)

    let epoch = DisplayEpoch()
    let start = epoch.issued
    let same = DisplaySnapshot(displays: docked.displays, screens: laptopOnly.screens)
    #expect(!same.replaces(previous, epoch: epoch, since: start))
    let fresh = DisplaySnapshot(displays: docked.displays, screens: docked.screens)
    #expect(fresh.replaces(previous, epoch: epoch, since: start))
    let plan = try #require(session.plan(screens: fresh.screens))
    expectPlaced(plan, session.setup, session.model, config, docked)
    #expect(change.retry(arrangement: session.setup.current, plan: plan) == .none)

    epoch.apply(epoch.issue())
    #expect(!fresh.replaces(previous, epoch: epoch, since: start))
  }

  @Test(
    arguments: [
      // before, now, target -> raised
      (nil, nil, w(1, 1), nil),  // focus never moved
      (nil, w(9, 9), w(1, 1), w(1, 1)),  // macOS focused a hidden window
      (w(1, 1), w(1, 1), w(1, 1), nil),  // still focused: nothing to steal back
      (w(1, 1), w(2, 1), w(1, 1), nil),  // the user focused another shown window: moved on
      (w(1, 1), w(9, 9), w(1, 1), w(1, 1)),  // macOS left focus on a hidden window
      (w(1, 1), nil, w(1, 1), w(1, 1)),  // focus fell to nothing
      (w(2, 1), w(2, 1), w(1, 1), nil),  // focus did not move: a repeat steals nothing
      (w(1, 1), w(2, 1), nil, nil),
      (w(1, 1), w(1, 2), w(1, 1), nil),  // an unmanaged dialog of the same app
      (w(1, 1), w(8, 1), w(1, 1), nil),  // Spotlight or an ignored app
      (nil, w(8, 1), w(1, 1), nil),  // Settings at observation start
    ] as [(WindowID?, WindowID?, WindowID?, WindowID?)])
  func focusComesBackOnlyIfTheUserHasNotMovedOn(
    _ before: WindowID?, _ now: WindowID?, _ target: WindowID?, _ raised: WindowID?
  ) {
    var model = SpaceModel(names: ["Shown", "Hidden"])
    model.adopt(w(1, 1), into: model.spaceOrder[0])
    model.adopt(w(2, 1), into: model.spaceOrder[0])
    model.adopt(w(9, 9), into: model.spaceOrder[1])
    #expect(
      FocusRestore.window(
        before: before, now: now, target: target, onScreen: [w(1, 1), w(2, 1)], model: model
      ) == raised)
  }

  @Test(arguments: [false, true])
  func explicitLossOfAppOrWindowRestoresTheRecordedFocus(hasApp: Bool) throws {
    let model = makeModel(makeConfig())
    let before = try #require(model.focusTarget)
    let gate = OwnerGate(clock: { 0 })
    let focus = gate.focusedWindow(
      systemWide: w(0, 0), frontmost: { .success(nil) }, owner: \.pid,
      copy: { _, name in
        if hasApp && name == kAXFocusedApplicationAttribute { return (.success, w(1, 0)) }
        return (.noValue, nil)
      })
    let now = try focus.get()
    #expect(
      FocusRestore.window(
        before: before, now: now, target: before, onScreen: [before], model: model) == before)
  }

  @Test(arguments: [AXError.attributeUnsupported, .failure, .cannotComplete])
  func unreadableFocusIsNotAnEmptyDesktop(error: AXError) {
    let expected: FrameError = error == .cannotComplete ? .unresponsive : .rejected
    for failed in [
      kAXFocusedApplicationAttribute, kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute,
      kAXWindowAttribute,
    ] {
      let gate = OwnerGate(clock: { 0 })
      let focus = gate.focusedWindow(
        systemWide: 0, frontmost: { .success(nil) }, owner: { $0 },
        copy: { _, name in
          if name == failed { return (error, nil) }
          if name == kAXFocusedApplicationAttribute { return (.success, 1) }
          if failed == kAXWindowAttribute && name == kAXFocusedUIElementAttribute {
            return (.success, 2)
          }
          return (.noValue, nil)
        })
      #expect(focus == .failure(expected), "\(failed)")
    }
  }

  @Test func unsupportedPanelFocusCannotBeOverriddenByTheFrontmostApp() {
    let gate = OwnerGate(clock: { 0 })
    let focus = gate.focusedWindow(
      systemWide: Int32(0), frontmost: { .success(1) }, owner: { $0 },
      copy: { element, name in
        if name == kAXFocusedApplicationAttribute { return (.success, 2) }
        return element == 2 ? (.attributeUnsupported, nil) : (.success, 3)
      })
    #expect(focus == .failure(.rejected))
  }

  @Test(arguments: [false, true])
  func aPanelCanReportFocusThroughItsDescendant(useFrontmost: Bool) throws {
    let gate = OwnerGate(clock: { 0 })
    let panel = w(8, 1)
    let app = w(8, 0)
    let focus = gate.focusedWindow(
      systemWide: w(0, 0), frontmost: { .success(app) }, owner: \.pid,
      copy: { _, name in
        switch name {
        case kAXFocusedApplicationAttribute: return useFrontmost ? (.noValue, nil) : (.success, app)
        case kAXFocusedUIElementAttribute: return (.success, w(8, 2))
        case kAXWindowAttribute: return (.success, panel)
        default: return (.attributeUnsupported, nil)
        }
      })
    let now = try focus.get()
    #expect(now == panel)
    let model = makeModel(makeConfig())
    #expect(Arrangement.restack([w(10, 1)], focused: now, model: model).isEmpty)
  }

  @Test(arguments: [false, true])
  func unmanagedFocusPreventsActivationAndRestacking(hidden: Bool) {
    var model = SpaceModel(names: ["Shown", "Hidden"])
    let target = w(1, 1)
    let panel = w(2, 1)
    model.adopt(target, into: model.spaceOrder[hidden ? 1 : 0])
    let shown: Set<WindowID> = hidden ? [] : [target]
    #expect(
      FocusRestore.window(
        before: target, now: panel, target: target, onScreen: shown, model: model) == nil)
    #expect(Arrangement.restack([target], focused: panel, model: model).isEmpty)
  }

  @Test func attachedDialogsAndIgnoredWindowsKeepFocus() {
    var config = makeConfig()
    config.appRules = [.init(bundleID: "org.example.ignored", policy: .ignore)]
    var model = makeModel(config)
    let target = w(10, 1)
    let otherDisplay = w(20, 1)
    let dialog = w(10, 3)
    let ignored = w(50, 1)
    model.adopt(dialog, as: .attach)
    model.adopt(ignored, as: config.adoption(of: "org.example.ignored", resizable: true))

    for now in [dialog, ignored] {
      #expect(model.isAttached(now))
      #expect(
        FocusRestore.window(
          before: target, now: now, target: target, onScreen: [target, otherDisplay], model: model
        ) == nil)
      #expect(Arrangement.restack([target, otherDisplay], focused: now, model: model).isEmpty)
    }
  }

  @Test(arguments: [false, true])
  func wakeKeepsTheFirstFocusUntilScreensCatchUp(displaysReady: Bool) throws {
    let config = makeConfig()
    var session = SpaceSession(model: makeModel(config))
    session.setup.displaysChanged(docked.displays, model: session.model, saved: config.mappings)
    let before = w(10, 1)
    var change = PlacementChange()
    change.noteFocus(before)
    let early = session.setup.displaysChanged(
      displaysReady ? clamshell.displays : [], model: session.model, saved: config.mappings)
    let empty = change.take(changed: early, plan: session.plan(screens: []))
    #expect(empty == nil)

    change.noteFocus(nil)
    let later = session.setup.displaysChanged(
      clamshell.displays, model: session.model, saved: config.mappings)
    let plan = session.plan(screens: clamshell.screens)
    let settled = change.take(changed: later, plan: plan)
    let ready = try #require(settled)
    #expect(ready.changed)
    #expect(
      FocusRestore.window(
        before: ready.before, now: nil, target: session.model.focusTarget, onScreen: [before],
        model: session.model) == before)
    change.complete(stale: false)

    change.noteFocus(nil)
    change.noteFocus(before)
    let next = change.take(changed: false, plan: plan)
    let repeated = try #require(next)
    #expect(!repeated.changed)
    #expect(repeated.before == nil)
  }

  @Test(arguments: [false, true])
  func interruptedPlacementRetriesTheOriginalFocusOnce(failedShow: Bool) throws {
    let config = makeConfig()
    var session = SpaceSession(model: makeModel(config))
    var change = PlacementChange()
    let before = w(10, 1)
    let hidden = w(40, 1)
    change.noteFocus(before)
    let changed = session.setup.displaysChanged(
      docked.displays, model: session.model, saved: config.mappings)
    let plan = try #require(session.plan(screens: docked.screens))
    let first = change.take(changed: changed, plan: plan)
    #expect(first?.changed == true)
    // A failed show returns before completion; a newer event can interrupt tiling itself.
    if !failedShow { change.complete(stale: true) }
    #expect(change.retry(arrangement: session.setup.current, plan: plan) == .placement)

    change.noteFocus(hidden)
    let repeated = session.setup.displaysChanged(
      docked.displays, model: session.model, saved: config.mappings)
    #expect(!repeated)
    let retry = change.take(changed: repeated, plan: plan)
    let pass = try #require(retry)
    #expect(pass.changed)
    #expect(pass.before == before)
    #expect(
      FocusRestore.window(
        before: pass.before, now: hidden, target: session.model.focusTarget, onScreen: [before],
        model: session.model) == before)
    change.complete(stale: false)
    #expect(change.retry(arrangement: session.setup.current, plan: plan) == .none)
    change.noteFocus(hidden)
    let next = change.take(changed: repeated, plan: plan)
    #expect(next?.changed == false)
    #expect(next?.before == hidden)
  }

  @Test func aPendingSnapshotPreventsParkingUntilApplied() throws {
    var model = SpaceModel(names: ["One", "Two"])
    let window = w(1, 1)
    model.adopt(window, into: model.spaceOrder[0])
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(laptopOnly.displays, model: model, saved: [:])
    let client = ScriptedClient([window: CGRect(x: 20, y: 20, width: 600, height: 400)])
    let desktop = TestDesktop(client, screens: laptopOnly.screens)
    let epoch = DisplayEpoch()
    epoch.apply(epoch.issue())
    let pending = epoch.issue()
    let next = model.spaceOrder[1]
    let early = session.show(next, raise: false, settling: epoch.settling, desktop: desktop)
    #expect(early == .failure(.settling))
    #expect(client.moved.isEmpty)
    #expect(session.concealer.concealed.isEmpty)

    epoch.apply(pending)
    _ = try session.show(next, raise: false, settling: epoch.settling, desktop: desktop).get()
    #expect(client.moved == [window])
    #expect(session.concealer.concealed[window] != nil)
  }

  @Test func windowsTheOldScreenLeftShowingAreHiddenAgain() throws {
    let laptopScreen = screens[1]!
    let monitor = screens[20]!
    let window = w(5, 1)
    let restore = CGRect(x: 1100, y: 100, width: 600, height: 400)
    let client = Server([window: restore])
    var concealer = Concealer()
    #expect(try concealer.conceal(window, screens: [laptopScreen, monitor], client: client).get())
    let parked = client.frames[window]!

    // Still hidden on the same screens: nothing is written.
    client.writes = 0
    #expect(throws: Never.self) {
      try concealer.repark(window, screens: [laptopScreen, monitor], client: client).get()
    }
    #expect(client.writes == 0)

    // The monitor goes away and macOS pulls the window onto the laptop.
    client.frames[window] = CGRect(x: 100, y: 100, width: 600, height: 400)
    try concealer.repark(window, screens: [laptopScreen], client: client).get()
    #expect(Concealer.exposure(client.frames[window]!, on: [laptopScreen]) <= Concealer.maxExposure)
    #expect(client.frames[window] != parked)
    #expect(concealer.concealed[window]?.restore == restore)

    // Shown again on the laptop alone, it comes back where it can be reached.
    try concealer.reveal(window, screens: [laptopScreen], client: client).get()
    #expect(Concealer.isReachable(client.frames[window]!, on: [laptopScreen]))
  }

  @Test func anUnreadableWindowKeepsItsOriginalButNeedsFreshParkingProof() throws {
    let laptopScreen = screens[1]!
    let window = w(5, 1)
    let restore = CGRect(x: 100, y: 100, width: 600, height: 400)
    let client = Server([window: restore])
    var concealer = Concealer()
    _ = concealer.conceal(window, screens: [laptopScreen], client: client)
    client.frames[window] = restore
    client.unresponsive = true
    #expect(throws: ConcealError.self) {
      try concealer.repark(window, screens: [laptopScreen], client: client).get()
    }
    #expect(concealer.concealed[window]?.restore == restore)
    #expect(concealer.uncertain == [window])
    client.unresponsive = false
    #expect(try concealer.conceal(window, screens: [laptopScreen], client: client).get())
    #expect(Concealer.exposure(client.frames[window]!, on: [laptopScreen]) == 0)
  }

  /// Spaces 1 and 3 share one display, 2 and 4 the other. Every switch from 1 to 3 hides all of
  /// Space 1 (none minimized), leaves the other display alone and brings Space 3 back as it was.
  @Test(arguments: [false, true])
  func switchingSpacesOnOneDisplayHidesEveryOutgoingWindow(populated: Bool) throws {
    let config = makeConfig()
    let s = config.spaceOrder
    var model = SpaceModel(configuration: config)
    var frames: [WindowID: CGRect] = [:]
    func add(_ id: WindowID, _ space: Int, x: Int) {
      model.adopt(id, into: s[space])
      frames[id] = CGRect(x: x, y: 40 + frames.count * 30, width: 600, height: 400)
    }
    add(w(10, 1), 0, x: 1100)
    add(w(10, 2), 0, x: 1100)
    add(w(20, 1), 1, x: 100)
    add(w(40, 1), 3, x: 100)
    if populated {
      add(w(10, 3), 2, x: 1100)  // same app as Space 1's windows
      add(w(30, 1), 2, x: 1100)
    }
    model.focus(w(10, 1))
    let both = docked.screens
    let client = Server(frames)
    let desktop = TestDesktop(client, screens: both)
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(docked.displays, model: model, saved: config.mappings)

    func show(_ space: Int, hidden: [Int]) {
      let report = session.show(s[space], raise: false, desktop: desktop)
      #expect((try? report.get()) != nil)
      for id in session.model.space(s[space])!.windows {
        #expect(client.frames[id] == frames[id], "\(id)")
        #expect(session.concealer.concealed[id] == nil)
      }
      for id in hidden.flatMap({ session.model.space(s[$0])!.windows }) {
        #expect(Concealer.exposure(client.frames[id]!, on: both) == 0)
        #expect(session.concealer.concealed[id]?.restore == frames[id])
      }
      #expect(client.frames[w(20, 1)] == frames[w(20, 1)])  // the other display never moves
    }

    show(0, hidden: [2, 3])
    show(2, hidden: [0, 3])
    show(2, hidden: [0, 3])
    show(0, hidden: [2, 3])
  }

  /// Monocle on the laptop, Stack on the monitor, two windows of one app across them. A pass,
  /// in either display order, only restacks; it never brings the focused app's other window
  /// forward. Only an explicit focus asks for activation.
  @Test(arguments: [false, true])
  func passesRestackWithoutActivatingABackgroundSpace(reversed: Bool) {
    var model = SpaceModel(names: ["Laptop", "Monitor"])
    let (laptopSpace, monitorSpace) = (model.spaceOrder[0], model.spaceOrder[1])
    let (a, f, b) = (w(10, 1), w(30, 1), w(20, 1))  // a and x are one app
    let (x, y) = (w(10, 2), w(40, 1))
    for id in [a, f, b] { model.adopt(id, into: laptopSpace, floating: id == f) }
    for id in [x, y] { model.adopt(id, into: monitorSpace) }
    var states: [SpaceID: SpaceLayoutState] = [
      laptopSpace: SpaceLayoutState(layout: .monocle), monitorSpace: SpaceLayoutState(),
    ]
    let order = model.spaces.map(\.windows)

    /// One tile pass as `WindowObserver.tilePass` runs it: the arrangements and what it
    /// restacks for the window macOS has focused.
    func pass(focused: WindowID?) -> ([SpaceID: Arrangement], [WindowID]) {
      var placed: [SpaceID: Arrangement] = [:]
      var raised: [WindowID] = []
      let targets = [(laptopSpace, 1 as UInt32), (monitorSpace, 20)]
      for (id, display) in reversed ? targets.reversed() : targets {
        let space = model.space(id)!
        let input = LayoutInput(
          bounds: screens[display]!.visible, reserved: EdgeInsets(), gap: 8,
          windows: space.windows, floating: space.floating)
        states[id]!.focusChanged(to: space.lastFocus)
        let arrangement = states[id]!.arrange(
          input, focus: space.lastFocus, recency: space.recency)
        placed[id] = arrangement
        if let window = arrangement.raised { raised.append(window) }
      }
      return (placed, Arrangement.restack(raised, focused: focused, model: model))
    }

    // B, then the float F on the laptop: B stays under F and nothing is raised over F.
    model.focus(b)
    model.focus(f)
    var (placed, restacked) = pass(focused: f)
    #expect(placed[laptopSpace]?.tiles.map(\.window) == [b])
    #expect(placed[laptopSpace]?.raised == f)
    #expect(restacked.isEmpty)

    // Typing in x on the monitor: the laptop's Monocle window a, same app, is left alone.
    model.focus(a)
    model.focus(x)
    (placed, restacked) = pass(focused: x)
    #expect(placed[laptopSpace]?.tiles.map(\.window) == [a])
    #expect(restacked.isEmpty, "a pass must not move the key window of the focused app")
    // Typing in another app's window, the laptop keeps a in front without activating it.
    model.focus(y)
    (placed, restacked) = pass(focused: y)
    #expect(restacked == [a])

    // Repeated display notifications: no new setup and the same pass again.
    var tracker = SetupTracker()
    #expect(notify(&tracker, docked.displays, model: model, saved: [:]))
    #expect(!notify(&tracker, docked.displays, model: model, saved: [:]))
    #expect(!notify(&tracker, docked.displays.reversed(), model: model, saved: [:]))
    let again = pass(focused: y)
    #expect(again.0 == placed && again.1 == restacked)

    // An explicit focus of b asks for b and the laptop then shows it.
    let context = ActionContext(
      displays: [laptopSpace: screens[1]!.frame, monitorSpace: screens[20]!.frame])
    #expect(WindowActions.plan(.focusWindow(b), model: &model, context: context) == .focus(b))
    (placed, _) = pass(focused: y)
    #expect(placed[laptopSpace]?.tiles.map(\.window) == [b])
    #expect(placed[laptopSpace]?.raised == b)
    #expect(model.spaces.map(\.windows) == order, "stacking changes no membership or order")
  }
}

/// Simulates an app that keeps its title bar on screen.
private final class Server: ConcealClient {
  var frames: [WindowID: CGRect]
  var unresponsive = false
  var writes = 0

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    if unresponsive { return .failure(.unresponsive) }
    return frames[window].map { .success($0) } ?? .failure(.rejected)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    if unresponsive { return .failure(.unresponsive) }
    var placed = target
    placed.origin.y = min(target.minY, screens[1]!.frame.maxY - 24)
    frames[window] = placed
    writes += 1
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    if unresponsive { return .failure(.unresponsive) }
    return .success(false)
  }
}

private func notify(
  _ tracker: inout SetupTracker, _ displays: [DisplayDescriptor], model: SpaceModel,
  saved: [DisplaySetup: SetupMapping]
) -> Bool {
  tracker.displaysChanged(displays, model: model, saved: saved)
}
