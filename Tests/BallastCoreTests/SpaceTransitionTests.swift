import BallastCore
import CoreGraphics
import Foundation
import Testing

// The production Space transitions (SpaceSession.show, .focus, .send) against a scripted
// client and a temporary RecoveryStore. Each case checks together what WindowObserver used to
// coordinate by hand: the model it publishes, the Space each display shows, where the windows
// actually are, what was activated, and what the next session restores from the file.

private func w(_ pid: Int32, _ n: Int) -> WindowID { WindowID(pid: pid, number: n) }
private let (a1, a2, b1, b2, c1) = (w(10, 1), w(10, 2), w(20, 1), w(20, 2), w(30, 1))
private let all = [a1, a2, b1, b2, c1]

private func screen(_ id: UInt32, x: CGFloat) -> ScreenArea {
  let cocoa = CGRect(x: x, y: -800, width: 1000, height: 800)
  return ScreenArea(id: id, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let displays = [
  DisplayDescriptor(
    id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800)),
  DisplayDescriptor(
    id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1000, y: 0, width: 1000, height: 800)),
]
private let screens = [screen(1, x: 0), screen(20, x: 1000)]

/// Where each window is before anything is hidden, and where it comes back to.
private let home: [WindowID: CGRect] = Dictionary(
  uniqueKeysWithValues: all.enumerated().map { i, id in
    (id, CGRect(x: id == c1 ? 1100 : 100, y: 40 + CGFloat(i) * 20, width: 600, height: 400))
  })

typealias ScriptedDesktop = TestDesktop<ScriptedClient>

@Suite struct SpaceTransitionTests {
  // Spaces one and two share the laptop, three has the monitor. One shows with a1 focused,
  // two's windows are hidden, and three was focused before one.
  var config: Configuration = {
    var config = Configuration(spaces: (1...3).map { .init(id: UInt64($0), name: "Space \($0)") })
    let s = config.spaceOrder
    let roles: [ScreenRole] = [.builtIn, .builtIn, .external(1)]
    config.setMapping(
      SetupMapping(
        assignments: Dictionary(
          uniqueKeysWithValues: s.indices.map {
            (s[$0], SpaceAssignment(role: roles[$0], layout: .stack))
          })), for: DisplaySetup(hasBuiltIn: true, externalCount: 1))
    return config
  }()
  var one: SpaceID { config.spaceOrder[0] }
  var two: SpaceID { config.spaceOrder[1] }
  var three: SpaceID { config.spaceOrder[2] }

  func start() throws -> (SpaceSession, ScriptedDesktop) {
    var model = SpaceModel(configuration: config)
    for (id, space) in [(a1, one), (a2, one), (b1, two), (b2, two), (c1, three)] {
      model.adopt(id, into: space)
    }
    for id in [b2, b1, c1, a2, a1] { model.focus(id) }
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(displays, model: model, saved: config.mappings)
    let desktop = ScriptedDesktop(ScriptedClient(home), screens: screens)
    let hid = session.showShown(desktop: desktop)
    try #require((try? hid.get())?.concealed == [b1, b2])
    return (session, desktop)
  }

  @Test(arguments: [true, false])
  func placementRetriesOnlyAnExposedPark(acceptsMove: Bool) throws {
    var (session, desktop) = try start()
    let client = desktop.client
    let parked = try #require(client.frames[b1])
    let moves = client.moved
    let echo = session.concealer.noteParkedMove(b1, frame: parked, screens: screens)
    #expect(!echo)
    #expect(session.plan(screens: screens)?.conceal.isEmpty == true)

    let exposed = try #require(home[c1])
    client.frames[b1] = exposed
    let moved = session.concealer.noteParkedMove(b1, frame: exposed, screens: screens)
    let repeated = session.concealer.noteParkedMove(b1, frame: exposed, screens: screens)
    #expect(moved && !repeated)
    #expect(session.plan(screens: screens)?.conceal == [b1])
    #expect(client.moved == moves && session.concealer.uncertain == [b1])
    if !acceptsMove { client.writes[b1] = 0 }
    let result = session.showShown(desktop: desktop)
    if acceptsMove {
      #expect(try result.get().concealed == [b1])
      #expect(Concealer.exposure(client.frames[b1]!, on: screens) == 0)
      #expect(session.concealer.uncertain.isEmpty)
    } else {
      guard case .failure(.failed(let failure)) = result else {
        throw RefusalMissing(result: "\(result)")
      }
      #expect(failure.window == b1 && failure.stranded == [b1])
      #expect(client.frames[b1] == exposed && session.concealer.uncertain == [b1])
    }
    #expect(session.concealer.concealed[b1]?.restore == home[b1])
    let saved = try desktop.store.load().hidden.first { $0.window.id == b1 }
    #expect(saved?.restore == home[b1])
  }

  @Test func resumeReconcilesOnceAndFollowsFocusAcrossUndocking() throws {
    var (session, desktop) = try start()
    var tracker = TrackedApps()
    var recovery = Recovery()
    for pid in Set(all.map(\.pid)) {
      tracker.reconcile(pid: pid, listed: all.filter { $0.pid == pid }, alive: Set(all))
    }
    let name = try #require(tracker.name(of: b2))
    tracker.rename(name, to: "Draft")
    session.model.swap(b1, b2)
    session.model.setFloating(b1, true)
    let before = session.model
    let kept = recovery.revealForPause(
      live: { _ in true }, concealer: &session.concealer, appHidden: { _ in false },
      screens: desktop.screens, client: desktop.client)
    #expect(kept.isEmpty)
    #expect(desktop.client.frames == home)
    #expect(session.model == before)

    // A closed window, a terminated app, and a new window from the same app as two
    // existing ones. Its new float rule must not move either survivor.
    let newcomer = w(20, 3)
    desktop.client.frames[newcomer] = home[b1]
    let alive: Set = [a2, b1, b2, newcomer]
    let moves = desktop.client.moved
    var changed = config
    changed.setRule(.init(bundleID: "editor", space: one.rawValue, policy: .float))
    let rule = changed.adoption(of: "editor", resizable: true)
    let deltas = [
      tracker.terminate(30),
      tracker.reconcile(pid: 10, listed: [a2], alive: alive, afterPause: true),
      tracker.reconcile(
        pid: 20, listed: [b1, newcomer, b2, newcomer], alive: alive, afterPause: true),
    ]
    for delta in deltas {
      session.apply(
        delta, decisions: [b1: rule, b2: rule, newcomer: rule], fixed: [], recovery: &recovery,
        key: desktop.key)
    }
    desktop.screens = [screens[0]]
    let failed = session.resume(
      focused: b2, displays: [displays[0]], saved: config.mappings, desktop: desktop)
    #expect(failed == [])
    #expect(desktop.client.moved == moves)
    #expect(session.model.spaces.map(\.windows) == [[a2, newcomer], [b2, b1], []])
    #expect(session.model.space(one)?.floating == [newcomer])
    #expect(session.model.space(two)?.floating == [b1])
    #expect(session.model.focusTarget == b2)
    #expect(tracker.name(of: b2)?.nickname == "Draft")
    #expect(session.setup.visible == [.builtIn: two])
    let report = try session.showShown(desktop: desktop).get()
    #expect(report.concealed == [a2, newcomer])
    #expect(desktop.activated.isEmpty)
    let saved = try desktop.store.load()
    #expect(saved.spaces.map { $0.windows.map(\.id) } == [[a2, newcomer], [b2, b1], []])
  }

  @Test(arguments: [true, false])
  func resumeReparksAnUnrestoredWindowExposedByDocking(acceptsMove: Bool) throws {
    var model = SpaceModel(configuration: config)
    model.adopt(a1, into: one)
    model.adopt(b1, into: two)
    model.adopt(c1, into: two)
    model.adopt(b2, into: two)
    model.focus(a1)
    var session = SpaceSession(model: model)
    let laptop = DisplayDescriptor(
      id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1440, height: 900))
    let monitor = DisplayDescriptor(
      id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1440, y: -540, width: 2560, height: 1440))
    func area(_ display: DisplayDescriptor) -> ScreenArea {
      let f = display.frame
      let frame = CGRect(x: f.x, y: f.y, width: f.width, height: f.height)
      return ScreenArea(id: display.id, frame: frame, visible: frame, primaryHeight: 900)
    }
    let client = ScriptedClient(home)
    let desktop = ScriptedDesktop(client, screens: [area(laptop)])
    session.setup.displaysChanged([laptop], model: model, saved: config.mappings)
    _ = try session.showShown(desktop: desktop).get()
    var recovery = Recovery()
    client.minimized = [b1]
    desktop.hiddenApps = [c1.pid]
    client.writes[b2] = 0
    let kept = recovery.revealForPause(
      live: { _ in true }, concealer: &session.concealer,
      appHidden: { desktop.isAppHidden($0.pid) }, screens: desktop.screens, client: client)
    #expect(kept == [b1, b2, c1])
    if acceptsMove { client.writes[b2] = nil }
    let moves = client.moved.count
    desktop.screens.append(area(monitor))
    let old = try #require(client.frames[b2])
    #expect(Concealer.exposure(old, on: desktop.screens) == old.width * old.height)

    let failed = session.resume(
      focused: a1, displays: [laptop, monitor], saved: config.mappings, desktop: desktop)
    #expect(failed == (acceptsMove ? [] : [b2]))
    let placement = session.showShown(desktop: desktop)
    if acceptsMove {
      _ = try placement.get()
    } else {
      guard case .failure(.failed(let failure)) = placement else {
        throw RefusalMissing(result: "\(placement)")
      }
      #expect(failure.window == b2 && failure.stranded == [b2])
    }
    #expect(session.setup.visible == [.builtIn: one, .external(1): three])
    #expect(session.model == model)
    #expect(desktop.activated.isEmpty)
    let parked = try #require(client.frames[b2])
    #expect(client.moved.dropFirst(moves) == (acceptsMove ? [b2] : []))
    if acceptsMove {
      #expect(parked != old)
      #expect(Concealer.exposure(parked, on: desktop.screens) == 0)
    } else {
      #expect(parked == old)
    }
    let saved = try desktop.store.load()
    #expect(saved.hidden.map(\.window.id) == [b1, b2, c1])
    let record = try #require(saved.hidden.first { $0.window.id == b2 })
    #expect(record.parked == (acceptsMove ? parked : nil))
    #expect(record.restore == home[b2])
  }

  @Test(arguments: [true, false])
  func resumeDefersUserHidesOnTheNewlyShownMonitor(refusesWrites: Bool) throws {
    var model = SpaceModel(configuration: config)
    model.adopt(a1, into: one)
    model.adopt(b2, into: two)
    model.adopt(c1, into: three)
    model.adopt(b1, into: three)
    model.focus(a1)
    var session = SpaceSession(model: model)
    let client = ScriptedClient(home)
    let desktop = ScriptedDesktop(client, screens: [screens[0]])
    session.setup.displaysChanged([displays[0]], model: model, saved: config.mappings)
    _ = try session.showShown(desktop: desktop).get()
    desktop.hiddenApps = [c1.pid]
    client.minimized = [b1]
    var recovery = Recovery()
    let kept = recovery.revealForPause(
      live: { _ in true }, concealer: &session.concealer,
      appHidden: { desktop.isAppHidden($0.pid) }, screens: desktop.screens, client: client)
    #expect(kept == [b1, c1])
    #expect(session.save(to: desktop))
    let protected = try desktop.store.load().hidden
    let moves = client.moved.count
    if refusesWrites { client.writes = [b1: 0, c1: 0] }
    desktop.screens = screens
    let failed = session.resume(
      focused: a1, displays: displays, saved: config.mappings, desktop: desktop)
    #expect(failed == [])
    let result = try session.showShown(desktop: desktop).get()
    #expect(session.setup.visible == [.builtIn: one, .external(1): three])
    #expect(result.concealed == [b2] && result.revealed.isEmpty)
    #expect(client.moved.dropFirst(moves) == [b2])
    #expect(Concealer.exposure(client.frames[b2]!, on: screens) == 0)
    #expect(client.minimized == [b1] && desktop.isAppHidden(c1.pid))
    #expect(session.stranded(desktop: desktop).isEmpty)
    let saved = try desktop.store.load()
    #expect(saved.hidden.filter { $0.window.id != b2 } == protected)

    // Unhiding the app must not bring back the other app's minimized window.
    client.writes = [:]
    desktop.hiddenApps = []
    #expect(session.stranded(desktop: desktop) == [c1])
    let unhidden = try session.showShown(desktop: desktop).get()
    #expect(unhidden.revealed == [c1] && client.frames[c1] == home[c1])
    #expect(try desktop.store.load().hidden.map(\.window.id) == [b1, b2])
    client.minimized = []
    #expect(session.stranded(desktop: desktop) == [b1])
    let scheduled = session.reflows.note(
      b1, in: three, eligible: session.isRevealable(b1, desktop: desktop), shown: true,
      settling: false)
    #expect(scheduled)
    let pending = session.reflows.take(settling: false)
    #expect(pending == [three])
    let space = try #require(session.model.space(three))
    let pass = LayoutPass(
      space: space, screen: screens[1].id, role: .external(1), layout: .stack,
      state: SpaceLayoutState(),
      input: LayoutInput(bounds: screens[1].visible, windows: space.windows))
    let restored = try session.place(pass, desktop: desktop) { _ in }.get()
    #expect(restored.revealed == [b1])
    let frame = try #require(client.frames[b1])
    #expect(screens[1].visible.contains(frame))
    #expect(try desktop.store.load().hidden.map(\.window.id) == [b2])
    #expect(session.model == model && desktop.activated.isEmpty)
  }

  @Test(arguments: [false, true])
  func rejectedMinimizeReadKeepsNoticeUntilRetryOrUserHide(userMinimized: Bool) throws {
    var model = SpaceModel(configuration: config)
    model.adopt(a1, into: one)
    model.adopt(b2, into: three)
    model.adopt(b1, into: three)
    model.adopt(c1, into: three)
    model.focus(a1)
    var session = SpaceSession(model: model)
    let scripted = ScriptedClient(home)
    let gate = OwnerGate(clock: { 0 })
    let desktop = TestDesktop(GatedClient(scripted, gate: gate), screens: [screens[0]])
    session.setup.displaysChanged([displays[0]], model: model, saved: config.mappings)
    _ = try session.showShown(desktop: desktop).get()
    desktop.hiddenApps = [c1.pid]
    scripted.minimized = [b1]
    scripted.minimizedRejected = [b2]
    var recovery = Recovery()
    let kept = recovery.revealForPause(
      live: { _ in true }, concealer: &session.concealer,
      appHidden: { desktop.isAppHidden($0.pid) }, screens: desktop.screens,
      client: desktop.client)
    #expect(Set(kept) == [b1, b2, c1])
    #expect(session.save(to: desktop))
    let protected = try desktop.store.load().hidden
    // Dock on the left so the old parking spot on the right stays offscreen.
    let monitor = DisplayDescriptor(
      id: 20, isBuiltIn: false, frame: DisplayFrame(x: -1000, y: 0, width: 1000, height: 800))
    desktop.screens.append(screen(20, x: -1000))
    let moves = scripted.moved.count
    let parked = try #require(scripted.frames[b2])
    let failed = session.resume(
      focused: a1, displays: [displays[0], monitor], saved: config.mappings, desktop: desktop)
    #expect(failed == [])
    func notices() -> [String] {
      let trouble = TroubleState(
        cooling: gate.cooling, concealer: session.concealer,
        pending: recovery.pending(live: { _ in true }),
        stranded: session.stranded(desktop: desktop), name: { "App \($0)" })
      return AppTrouble.notices(access: .running, trouble: trouble)
    }
    let result = try session.showShown(desktop: desktop).get()
    #expect(session.setup.visible == [.builtIn: one, .external(1): three])
    #expect(result.revealed.isEmpty)
    #expect(scripted.moved.count == moves)
    #expect(scripted.frames[b2] == parked)
    #expect(Concealer.exposure(parked, on: desktop.screens) == 0)
    #expect(!session.isRevealable(b2, desktop: desktop))
    #expect(try desktop.store.load().hidden == protected)
    #expect(session.stranded(desktop: desktop) == [b2])
    #expect(notices().first?.contains("App \(b2.pid)") == true)
    #expect(gate.cooling.isEmpty)

    scripted.minimizedRejected = []
    if userMinimized { scripted.minimized.insert(b2) }
    let retried = try session.showShown(desktop: desktop).get()
    let saved = try desktop.store.load()
    if userMinimized {
      #expect(retried.revealed.isEmpty && scripted.moved.count == moves)
      #expect(scripted.frames[b2] == parked && saved.hidden == protected)
    } else {
      #expect(retried.revealed == [b2] && scripted.moved.dropFirst(moves) == [b2])
      let frame = try #require(scripted.frames[b2])
      #expect(Concealer.isReachable(frame, on: desktop.screens))
      #expect(saved.hidden == protected.filter { $0.window.id != b2 })
    }
    #expect(notices().isEmpty)
    #expect(scripted.minimized.contains(b1) && desktop.isAppHidden(c1.pid))
    #expect(session.model == model && desktop.activated.isEmpty)
  }

  enum MonocleResume: CaseIterable {
    case rejectedRead, rejectedWrite, stillOverflow, minimized, hiddenApp
  }

  @Test(arguments: MonocleResume.allCases)
  func resumeChecksOverflowAgainstTheNewMonocleLayout(_ scenario: MonocleResume) throws {
    var model = SpaceModel(configuration: config)
    model.adopt(a1, into: one)
    model.adopt(a2, into: one)
    model.focus(a1)
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(displays, model: model, saved: config.mappings)
    let client = ScriptedClient(home)
    let desktop = ScriptedDesktop(client, screens: screens)
    var recovery = Recovery()

    func tile() throws {
      let space = try #require(session.model.space(one))
      let members = space.windows.filter { session.isRevealable($0, desktop: desktop) }
      guard !members.isEmpty else { return }
      let pass = LayoutPass(
        space: space, screen: screens[0].id, role: .builtIn, layout: .monocle,
        state: SpaceLayoutState(),
        input: LayoutInput(bounds: screens[0].visible, windows: members))
      _ = try session.place(pass, desktop: desktop) { _ in }.get()
    }

    func trouble() -> TroubleState {
      TroubleState(
        cooling: [], concealer: session.concealer, pending: [],
        stranded: session.stranded(desktop: desktop), name: { "App \($0)" })
    }

    try tile()
    #expect(session.overflowed == [a2])
    let parked = try #require(client.frames[a2])
    switch scenario {
    case .rejectedRead: client.minimizedRejected = [a2]
    case .rejectedWrite, .stillOverflow: client.writes[a2] = 0
    case .minimized: client.minimized = [a2]
    case .hiddenApp: desktop.hiddenApps = [a2.pid]
    }
    let kept = recovery.revealForPause(
      live: { _ in true }, concealer: &session.concealer,
      appHidden: { desktop.isAppHidden($0.pid) }, screens: screens, client: client)
    #expect(kept == [a2])
    if scenario != .stillOverflow { session.remove(a1) }
    let failed = session.resume(
      focused: nil, displays: displays, saved: config.mappings, desktop: desktop)
    #expect(failed == [])
    _ = try session.showShown(desktop: desktop).get()
    if scenario == .rejectedWrite {
      #expect(throws: TransitionRefusal.self) { try tile() }
    } else {
      try tile()
    }
    #expect(client.frames[a2] == parked)
    #expect(Concealer.exposure(parked, on: screens) == 0)
    #expect(try desktop.store.load().hidden.map(\.window.id) == [a2])
    #expect(desktop.activated.isEmpty)
    #expect(client.moved == [a2])
    guard scenario == .rejectedRead || scenario == .rejectedWrite else {
      #expect(trouble().unresolved.isEmpty)
      return
    }

    #expect(session.model.focusTarget == a2)
    #expect(trouble().unresolved == [a2: "App 10"])
    let notices = AppTrouble.notices(access: .running, trouble: trouble())
    #expect(notices.first?.contains("Retry Restore") == true)
    client.minimizedRejected = []
    client.writes = [:]
    #expect(session.stranded(desktop: desktop) == [a2])
    _ = try session.showShown(desktop: desktop).get()
    try tile()
    let restored = try #require(client.frames[a2])
    #expect(Concealer.isReachable(restored, on: screens))
    #expect(try desktop.store.load().hidden.isEmpty)
    #expect(trouble().unresolved.isEmpty)
    #expect(session.model.focusTarget == a2 && desktop.activated.isEmpty)
  }

  @Test func pausedQuitKeepsFailedHidesAndRetryLeavesCleanRecovery() throws {
    var (session, desktop) = try start()
    let model = session.model
    var recovery = Recovery()
    desktop.client.writes[b1] = 0
    for _ in 0..<2 {
      let unresolved = recovery.revealForPause(
        live: { _ in true }, concealer: &session.concealer, appHidden: { _ in false },
        screens: screens, client: desktop.client)
      #expect(unresolved == [b1])
      #expect(session.save(to: desktop))
      let saved = try desktop.store.load()
      #expect(saved.hidden.map(\.window.id) == [b1])
      #expect(saved.hidden.first?.restore == home[b1])
      #expect(saved.spaces.map { $0.windows.map(\.id) } == model.spaces.map(\.windows))
    }
    desktop.client.writes[b1] = nil
    let remaining = recovery.revealForPause(
      live: { _ in true }, concealer: &session.concealer, appHidden: { _ in false },
      screens: screens, client: desktop.client)
    #expect(remaining.isEmpty)
    #expect(session.save(to: desktop))
    #expect(try desktop.store.load().hidden.isEmpty)
    #expect(desktop.client.frames == home)
    #expect(desktop.activated.isEmpty)
    let failed = session.resume(
      focused: nil, displays: displays, saved: config.mappings, desktop: desktop)
    #expect(failed == [])
    _ = try session.showShown(desktop: desktop).get()
    try expectDesktop(session, desktop, model: model, shows: one, hidden: [b1, b2], activated: [])
  }

  /// The published model and shown Spaces, the windows' actual frames, the activations and
  /// the file the next session starts from, all against what was committed. The monitor's
  /// window never moves.
  func expectDesktop(
    _ session: SpaceSession, _ desktop: ScriptedDesktop, model: SpaceModel, shows laptop: SpaceID,
    hidden: Set<WindowID>, activated: [WindowID], tiled: Set<WindowID> = [],
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    #expect(session.model == model, sourceLocation: sourceLocation)
    #expect(
      session.setup.visible == [.builtIn: laptop, .external(1): three],
      sourceLocation: sourceLocation)
    #expect(Set(session.concealer.concealed.keys) == hidden, sourceLocation: sourceLocation)
    for id in all {
      let frame = try #require(desktop.client.frames[id])
      if hidden.contains(id) {
        #expect(
          Concealer.exposure(frame, on: screens) == 0, "\(id)", sourceLocation: sourceLocation)
        #expect(
          session.concealer.concealed[id]?.restore == home[id], sourceLocation: sourceLocation)
      } else if tiled.contains(id) {
        let tiles = try #require(session.placedFrames[laptop])
        let tile = try #require(tiles.first { $0.window == id })
        #expect(frame == tile.frame.integral && screens[0].visible.contains(frame))
      } else {
        #expect(frame == home[id], "\(id)", sourceLocation: sourceLocation)
      }
    }
    #expect(!desktop.client.moved.contains(c1), sourceLocation: sourceLocation)
    #expect(desktop.activated == activated, sourceLocation: sourceLocation)
    #expect(desktop.released.isEmpty, sourceLocation: sourceLocation)

    let saved = try desktop.store.load()
    #expect(saved.shown == model.focusedSpace.rawValue, sourceLocation: sourceLocation)
    #expect(Set(saved.hidden.map(\.window.id)) == hidden, sourceLocation: sourceLocation)
    for record in saved.hidden {
      #expect(record.restore == home[record.window.id], sourceLocation: sourceLocation)
    }
    var next = SpaceModel(configuration: config)
    var recovery = Recovery(saved)
    if let space = recovery.shown { next.focusSpace(space) }
    for id in all.reversed() {
      #expect(
        recovery.place(id, key: desktop.key(id)!, in: &next), sourceLocation: sourceLocation)
    }
    #expect(next.focusedSpace == model.focusedSpace, sourceLocation: sourceLocation)
    #expect(
      next.spaces.map(\.windows) == model.spaces.map(\.windows), sourceLocation: sourceLocation)
  }

  /// Plans `action` as WindowObserver does and returns the rollback with the step.
  func begin(_ action: WindowAction, _ session: inout SpaceSession) -> (ActionStep, ActionRollback)
  {
    let context = ActionContext(
      displays: [one: screens[0].frame, three: screens[1].frame],
      resolution: session.setup.current?.resolution)
    return WindowActions.begin(
      action, model: &session.model, setup: session.setup, context: context)
  }

  // MARK: Direct switches

  @Test func aSwitchCommitsTheModelTheDisplayAndTheFileTogether() throws {
    var (session, desktop) = try start()
    var expected = session.model
    let (step, rollback) = begin(.showSpace(two), &session)
    #expect(step == .show(two))
    let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect((try? result.get())?.concealed == [a1, a2])
    expected.focusSpace(two)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a1, a2], activated: [b1])
  }

  @Test(arguments: [true, false])
  func switchingToAnEmptySpaceReleasesFocusOnlyWhenRaising(raise: Bool) throws {
    var (session, desktop) = try start()
    for id in [b1, b2] {
      session.model.remove(id)
      session.concealer.forget(id)
      desktop.client.frames[id] = nil
    }
    let (_, rollback) = begin(.showSpace(two), &session)
    let report = try session.show(two, raise: raise, rollback: rollback, desktop: desktop).get()
    #expect(report.concealed == [a1, a2] && session.isShown(two))
    #expect(desktop.released == (raise ? [[a1, a2]] : []))
    #expect(desktop.activated.isEmpty)
  }

  @Test(arguments: [true, false])
  func switchSkipsAnExcludedLastFocus(siblingAvailable: Bool) throws {
    var (session, desktop) = try start()
    desktop.client.minimized = siblingAvailable ? [b1] : [b1, b2]
    _ = try session.show(two, raise: true, desktop: desktop).get()
    #expect(desktop.activated == (siblingAvailable ? [b2] : []))
    #expect(desktop.released == (siblingAvailable ? [] : [[a1, a2]]))
    if siblingAvailable { #expect(session.model.focusTarget == b2) }
  }

  @Test func refusedFocusReleaseRestoresTheShownSpace() throws {
    var (session, desktop) = try start()
    desktop.hiddenApps = [b1.pid]
    desktop.refusesFocus = true
    let before = session.model
    let result = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("Expected refused focus release, got \(result)")
      return
    }
    #expect(failure.step == .focus && failure.window == a1 && failure.stranded.isEmpty)
    try expectDesktop(
      session, desktop, model: before, shows: one, hidden: [b1, b2], activated: [])
  }

  /// Displays change after the restore frames are saved but before the first move.
  @Test func anInterruptedSwitchMovesNothingAndKeepsTheCommittedFile() throws {
    var (session, desktop) = try start()
    let original = session.model
    desktop.displaysChange = true
    let (_, rollback) = begin(.showSpace(two), &session)
    let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect(result == .failure(.notPrepared))
    #expect(desktop.client.moved == [b1, b2])  // the starting hides only
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
    // While attempted, the file kept the committed model, with the pending restore frames.
    #expect(desktop.written.allSatisfy { $0.shown == one.rawValue })
    let pending = desktop.written.dropLast().last
    #expect(Set(pending?.hidden.map(\.window.id) ?? []) == [a1, a2, b1, b2])
    #expect(pending?.spaces == desktop.written.last?.spaces)
  }

  /// The second outgoing window refuses; the first comes back, then a retry succeeds.
  @Test func aSecondWindowFailureRollsBackAndARetryCommits() throws {
    var (session, desktop) = try start()
    let original = session.model
    desktop.client.writes[a2] = 0
    var (_, rollback) = begin(.focusWindow(b2), &session)
    let failed = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = failed else {
      Issue.record("\(failed)")
      return
    }
    #expect(failure.window == a2 && failure.step == .conceal && failure.stranded == [])
    #expect(desktop.failedMoves == 1)
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
    #expect(session.model.focusTarget == a1 && session.model.previousSpace == three)

    desktop.client.writes[a2] = nil
    (_, rollback) = begin(.focusWindow(b2), &session)
    let retried = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect((try? retried.get())?.revealed == [b1, b2])
    var expected = original
    expected.focus(b2)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a1, a2], activated: [b2])
  }

  /// a1 hides, a2 refuses, and a1 refuses to come back: the model and displays roll back,
  /// a1 is reported and its record, with the frame it had, survives into the next session.
  /// It counts as trouble until a later pass puts it back; Space two's parked windows never do.
  @Test func aFailedRestoreKeepsTheStrandedWindowRecoverable() throws {
    var (session, desktop) = try start()
    let original = session.model
    #expect(session.stranded(desktop: desktop) == [])
    desktop.client.writes = [a1: 1, a2: 0]
    let (_, rollback) = begin(.showSpace(two), &session)
    let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.window == a2 && failure.stranded == [a1])
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [a1, b1, b2], activated: [])
    #expect(session.stranded(desktop: desktop) == [a1])
    let trouble = TroubleState(
      cooling: [], concealer: session.concealer, pending: [a1],
      stranded: session.stranded(desktop: desktop), name: { _ in "Notes" })
    #expect(trouble.unresolved == [a1: "Notes"] && trouble.unresponsive.isEmpty)

    desktop.client.writes = [:]
    #expect((try? session.showShown(desktop: desktop).get())?.revealed == [a1])
    #expect(session.stranded(desktop: desktop) == [])
  }

  @Test func anUnavailableDisplayLeavesEverythingAsItWas() throws {
    var (session, desktop) = try start()
    let original = session.model
    // The monitor's screen has not arrived yet: nothing may be placed.
    desktop.screens = [screens[0]]
    var (_, rollback) = begin(.showSpace(two), &session)
    #expect(
      session.show(two, raise: true, rollback: rollback, desktop: desktop)
        == .failure(.noScreens))
    desktop.screens = screens
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])

    // No recognized setup at all: no display to show the Space on.
    var bare = SpaceSession(model: session.model)
    bare.concealer = session.concealer
    (_, rollback) = begin(.showSpace(two), &bare)
    #expect(
      bare.show(two, raise: true, rollback: rollback, desktop: desktop) == .failure(.noDisplay))
    #expect(bare.model == original && bare.setup.visible == [:])
  }

  @Test func aSaveFailureBeforeTheMoveMovesNothing() throws {
    var (session, desktop) = try start()
    let original = session.model
    let file = try desktop.store.load()
    desktop.failSaves = true
    let (_, rollback) = begin(.showSpace(two), &session)
    let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect(result == .failure(.notPrepared))
    #expect(desktop.client.moved == [b1, b2])
    #expect(try desktop.store.load() == file)
    desktop.failSaves = false
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
  }

  // MARK: Focus from outside Ballast

  @Test func externalFocusShowsTheHiddenSpaceWithoutActivating() throws {
    var (session, desktop) = try start()
    var expected = session.model
    #expect(session.isPlainFocus(a2) && !session.isPlainFocus(b1))
    #expect(session.focus(a2, desktop: desktop) == .focused)
    expected.focus(a2)
    #expect(session.model == expected)
    guard case .switched(.success) = session.focus(b1, desktop: desktop) else {
      Issue.record("not switched")
      return
    }
    expected.focus(b1)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a1, a2], activated: [])
    #expect(session.focus(w(99, 1), desktop: desktop) == .ignored)
  }

  @Test func refusedExternalFocusPutsFocusHistoryBack() throws {
    var (session, desktop) = try start()
    let original = session.model
    desktop.client.writes[b1] = 0
    guard case .switched(.failure(.failed(let failure))) = session.focus(b1, desktop: desktop)
    else {
      Issue.record("not refused")
      return
    }
    #expect(failure.window == b1 && failure.step == .reveal)
    #expect(session.model.space(two)?.recency == original.space(two)?.recency)
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
  }

  // MARK: Sends

  @Test(arguments: [
    (SpaceMiniature.Target.before(b1), [c1, b1, b2], [WindowID]()),
    (.after(b1), [b1, c1, b2], []),
    (.exchange(b2), [b1, c1], [b2]),
    (.append, [b1, b2, c1], []),
  ])
  func miniatureDropSurvivesUndockingAndRedocking(
    target: SpaceMiniature.Target, destination: [WindowID], source: [WindowID]
  ) throws {
    var rig = try DropRig()
    let desktop = rig.desktop
    let docked = rig.session.setup
    let before = rig.session.model
    let moves = desktop.client.moved
    let saves = desktop.written.count
    // Drag from the external display to a hidden Space with two windows of the same app.
    let map = try #require(
      rig.session.miniature(dragging: c1, to: two, desktop: desktop, config: config))
    let projection = try #require(map.project(target))
    let drop = try #require(map.drop(target, name: rig.tracker.name(of:)))
    #expect(projection.destination.windows == destination && projection.source.windows == source)
    #expect(rig.session.model == before && rig.session.setup == docked)
    #expect(desktop.client.moved == moves && desktop.written.count == saves)

    let (step, _) = rig.session.beginAction(.drop(drop), context: .init(), desktop: desktop)
    guard case .drop(let released) = step else {
      Issue.record("Expected the highlighted drop, got \(step)")
      return
    }
    _ = try rig.session.drop(released, tracker: rig.tracker, desktop: desktop, config: config).get()
    let committed = try #require(
      rig.session.miniature(dragging: a2, to: two, desktop: desktop, config: config))
    #expect(committed.preview == projection.preview)
    #expect(rig.session.setup == docked)

    let order = [[a1, a2], destination, source]
    for count in [2, 1, 2] {
      if count != desktop.screens.count {
        desktop.screens = Array(screens.prefix(count))
        rig.session.setup.displaysChanged(
          Array(displays.prefix(count)), model: rig.session.model, saved: config.mappings)
        _ = try rig.session.showShown(desktop: desktop).get()
      }
      #expect(rig.session.setup.visible.count == count)
      #expect(rig.session.model.spaces.map(\.windows) == order)
      #expect(rig.session.model.focusedSpace == one && rig.session.model.focusTarget == a1)
      #expect(rig.session.setup.visible[.builtIn] == one && desktop.activated.isEmpty)
      let saved = try desktop.store.load()
      #expect(saved.spaces.map { $0.windows.map(\.id) } == order)
    }
    // The tracker now also remembers the laptop-only setup visited during the drop test.
    #expect(rig.session.setup.current == docked.current)
    #expect(rig.session.setup.visible == docked.visible)
    #expect(rig.session.setup.moves == docked.moves)
  }

  @Test func sendWithoutFollowActivatesTheSourcesNextWindow() throws {
    var (session, desktop) = try start()
    var expected = session.model
    let (step, rollback) = begin(.send(to: two, follow: false), &session)
    guard case .send(let id, let from, _, let to, let follow) = step else {
      Issue.record("\(step)")
      return
    }
    let (sent, followed) = session.send(
      id, from: from, to: to, follow: follow, rollback: rollback, desktop: desktop)
    #expect((try? sent.get())?.concealed == [a1] && followed == nil)
    _ = WindowActions.plan(.send(to: two, follow: false), model: &expected, context: .init())
    expected.focus(a2)
    #expect(session.model.previousWindow == a1)
    try expectDesktop(
      session, desktop, model: expected, shows: one, hidden: [a1, b1, b2], activated: [a2],
      tiled: [a2])
  }

  @Test func sendAndFollowShowsTheWindowAtItsDestination() throws {
    var (session, desktop) = try start()
    let (step, rollback) = begin(.send(to: two, follow: true), &session)
    #expect(step == .send(a1, from: one, at: 0, to: two, follow: true))
    let (sent, followed) = session.send(
      a1, from: one, to: two, follow: true, rollback: rollback, desktop: desktop)
    let report = try sent.get()
    #expect(report.concealed == [a2] && report.revealed == [b1, b2])
    #expect(try followed?.get() == report)
    #expect(session.model.focusTarget == a1 && session.model.previousSpace == one)
    #expect(session.model.space(one)?.lastFocus == a2)
    var expected = rollback.model
    _ = WindowActions.plan(.send(to: two, follow: true), model: &expected, context: .init())
    expected.focusSpace(two)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a2], activated: [a1],
      tiled: [a1, b1, b2])
  }

  @Test func aRefusedFollowRollsBackTheSend() throws {
    var (session, desktop) = try start()
    desktop.client.writes[a2] = 0
    let (_, rollback) = begin(.send(to: two, follow: true), &session)
    let (sent, followed) = session.send(
      a1, from: one, to: two, follow: true, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = sent else {
      Issue.record("\(sent)")
      return
    }
    #expect(failure.window == a2 && failure.step == .conceal && followed == nil)
    try expectDesktop(
      session, desktop, model: rollback.model, shows: one, hidden: [b1, b2], activated: [])
  }

  @Test func aRefusedSendPutsTheWindowBackInItsSpace() throws {
    var (session, desktop) = try start()
    let original = session.model
    desktop.client.writes[a1] = 0
    let (_, rollback) = begin(.send(to: two, follow: true), &session)
    let (sent, followed) = session.send(
      a1, from: one, to: two, follow: true, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = sent else {
      Issue.record("\(sent)")
      return
    }
    #expect(failure.window == a1 && followed == nil)
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
  }

  /// Planning detaches a grouped window (dissolving the pair); a refused send or follow-send
  /// restores the group, its order, active member, ownership and recency.
  @Test(arguments: [false, true])
  func aRefusedSendRestoresAGroupedWindowDetachedInPlanning(follow: Bool) throws {
    var (session, desktop) = try start()
    session.model.group(a2, with: a1)
    session.model.focus(a1)
    let original = session.model
    #expect(original.space(one)?.stackGroups.map(\.members) == [[a1, a2]])
    #expect(original.space(one)?.stackGroups.first?.active == a1)
    desktop.client.writes[a1] = 0
    let (_, rollback) = begin(.send(to: two, follow: follow), &session)
    #expect(session.model.space(one)?.stackGroups.isEmpty == true)
    let (sent, followed) = session.send(
      a1, from: one, to: two, follow: follow, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = sent else {
      Issue.record("\(sent)")
      return
    }
    #expect(failure.window == a1 && followed == nil)
    #expect(session.model == original)
    #expect(session.model.space(one)?.stackGroups.map(\.members) == [[a1, a2]])
    #expect(session.model.space(one)?.stackGroups.first?.active == a1)
    #expect(session.model.space(one)?.windows == original.space(one)?.windows)
    #expect(session.model.focusTarget == original.focusTarget)
    #expect(session.model.previousWindow == original.previousWindow)
    #expect(session.model.previousSpace == original.previousSpace)
  }

  // MARK: Late recovered windows

  /// A clean quit showed every window, so Space two's windows have membership but no hide
  /// record. On relaunch b's owner answers only after the first placement, as
  /// WindowObserver.apply sees it: the recovered windows go back to two and ask for the
  /// placement WindowObserver then runs (show-shown, then a tile pass raising nothing).
  func relaunchWithLateOwner(_ desktop: ScriptedDesktop) throws -> (SpaceSession, SpaceModel) {
    var quit = SpaceModel(configuration: config)
    for (id, space) in [(a1, one), (a2, one), (b1, two), (b2, two), (c1, three)] {
      quit.adopt(id, into: space)
    }
    var recovery = Recovery(
      RecoveryState(model: quit, shown: one, concealer: Concealer(), key: desktop.key))
    var session = SpaceSession(model: SpaceModel(configuration: config))
    if let shown = recovery.shown { session.model.focusSpace(shown) }
    session.setup.displaysChanged(displays, model: session.model, saved: config.mappings)
    let rule = Adoption.place(space: nil, floating: false)
    for id in [a1, a2, c1] {
      #expect(recovery.adopt(id, key: desktop.key(id), as: rule, in: &session.model))
    }
    desktop.carried = recovery
    #expect((try? session.showShown(desktop: desktop).get())?.concealed == [])
    #expect(desktop.client.moved.isEmpty)
    for id in [b1, b2] {
      #expect(recovery.adopt(id, key: desktop.key(id), as: rule, in: &session.model))
    }
    desktop.carried = recovery
    return (session, quit)
  }

  @Test func aLateWindowOfAHiddenSpaceIsHiddenWithoutActivatingAnything() throws {
    let desktop = ScriptedDesktop(ScriptedClient(home), screens: screens)
    var (session, quit) = try relaunchWithLateOwner(desktop)
    let result = session.showShown(desktop: desktop)
    #expect((try? result.get())?.concealed == [b1, b2])
    #expect(session.model.spaces.map(\.windows) == quit.spaces.map(\.windows))
    try expectDesktop(
      session, desktop, model: session.model, shows: one, hidden: [b1, b2], activated: [])
  }

  @Test func renamedMembersReturnAfterCleanQuitDespiteANewTitleMatch() throws {
    var rules = config
    rules.setRule(
      .init(
        bundleID: "editor", policy: .ignore,
        match: .init(field: .title, comparison: .startsWith, value: "Preview")))
    let original = rules.adoption(of: "editor", resizable: true, title: "Document")
    var (session, desktop) = try start()
    var recovery = Recovery()
    let kept = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &session.concealer, screens: screens,
      client: desktop.client)
    try #require(kept.isEmpty && session.save(to: desktop))
    let clean = try desktop.store.load()
    try #require(clean.hidden.isEmpty && desktop.client.frames == home)

    recovery = Recovery(clean)
    session = SpaceSession(model: SpaceModel(configuration: rules))
    session.setup.displaysChanged(displays, model: session.model, saved: rules.mappings)
    for id in [a1, a2, c1] {
      #expect(recovery.adopt(id, key: desktop.key(id), as: original, in: &session.model))
    }
    desktop.carried = recovery
    _ = try session.showShown(desktop: desktop).get()
    var tracker = WindowTracker()
    let newcomer = w(b1.pid, 3)
    let windows = [b2, newcomer, b1]
    var decisions: [WindowID: Adoption] = [:]
    let listed = windows.filter { id in
      decisions[id] = recovery.listingDecision(for: desktop.key(id)!) {
        #expect(id == newcomer, "Saved members must not trigger rule-specific AX reads")
        return rules.adoption(of: "editor", resizable: true, title: "Preview Document")
      }
      return true
    }
    let delta = tracker.reconcile(pid: b1.pid, listed: listed, alive: Set(windows))
    try #require(delta.added == [b2, newcomer, b1])
    for id in delta.added {
      let placed = recovery.adopt(id, key: desktop.key(id), as: decisions[id], in: &session.model)
      #expect(placed == (id != newcomer))  // the Ignore-rule newcomer only attaches
    }
    #expect(session.model.isAttached(newcomer))
    desktop.carried = recovery
    _ = try session.showShown(desktop: desktop).get()
    #expect(session.model.space(two)?.windows == [b1, b2])
    try expectDesktop(
      session, desktop, model: session.model, shows: one, hidden: [b1, b2], activated: [])
  }

  @Test(arguments: [false, true], [false, true])
  func lateFullscreenRecoveryWaitsForTheDesktop(shown: Bool, ignoresMoves: Bool) throws {
    let fullscreen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let client = ScriptedClient([a1: fullscreen])
    let desktop = ScriptedDesktop(client, screens: screens)
    let key = try #require(desktop.key(a1))
    let space = shown ? one : two
    var saved = RecoveryState()
    saved.shown = one.rawValue
    saved.spaces = [.init(id: space.rawValue, windows: [key], floating: [key])]
    saved.hidden = [RecoveryRecord(window: key, restore: home[a1]!)]
    var recovery = Recovery(saved)
    var session = SpaceSession(model: SpaceModel(configuration: config))
    session.setup.displaysChanged(displays, model: session.model, saved: config.mappings)
    desktop.carried = recovery
    _ = try session.showShown(desktop: desktop).get()

    var tracker = WindowTracker()
    let delta = tracker.reconcile(pid: a1.pid, listed: [a1], alive: [a1])
    let decision = recovery.listingDecision(for: key) { .attach }
    try #require(
      session.apply(
        delta, decisions: [a1: decision], fixed: [], recovery: &recovery, key: desktop.key))
    let model = session.model
    try #require(model.spaceID(containing: a1) == space && session.isShown(space) == shown)
    var writes: [WindowID] = []
    client.beforeWrite = { writes.append($0) }
    if ignoresMoves { client.ignoresMoves = [a1] }
    desktop.fullscreen = [a1]
    func retry(_ now: Double, settling: Bool = false, force: Bool = false) -> Bool {
      let taken = session.retryRecovery(
        &recovery, now: now, force: force, settling: settling, desktop: desktop)
      desktop.carried = recovery
      return taken
    }
    for now in [1.0, 2] {
      #expect(!retry(now, force: now == 2))
      _ = try session.showShown(desktop: desktop).get()
      #expect(try desktop.store.load().hidden == saved.hidden)
      #expect(writes.isEmpty && client.frames[a1] == fullscreen)
    }

    desktop.fullscreen = []
    desktop.hiddenApps = [a1.pid]
    #expect(!retry(3))
    desktop.hiddenApps = []
    #expect(!retry(4, settling: true))
    #expect(writes.isEmpty && recovery.leftover.hidden == saved.hidden)
    client.ignoresMoves = []
    try #require(retry(5))
    #expect(writes == (shown ? [a1] : []))
    _ = try session.showShown(desktop: desktop).get()
    #expect(!retry(6))
    _ = try session.showShown(desktop: desktop).get()
    #expect(writes == [a1] && desktop.activated.isEmpty && session.model == model)
    let records = try desktop.store.load().hidden
    if shown {
      #expect(client.frames[a1] == home[a1] && records.isEmpty)
    } else {
      let parked = try #require(client.frames[a1])
      #expect(Concealer.exposure(parked, on: screens) == 0)
      #expect(records == [RecoveryRecord(window: key, restore: home[a1]!, parked: parked)])
    }
  }

  @Test func fullscreenAfterTakeoverDefersAnUnverifiedReveal() throws {
    let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let desktop = ScriptedDesktop(ScriptedClient([a1: frame]), screens: screens)
    var session = SpaceSession(model: SpaceModel(configuration: config))
    session.model.adopt(a1, into: one, floating: true)
    session.setup.displaysChanged(displays, model: session.model, saved: config.mappings)
    let record = RecoveryRecord(window: desktop.key(a1)!, restore: home[a1]!)
    var writes = 0
    desktop.client.beforeWrite = { _ in writes += 1 }
    try #require(
      try session.concealer.adopt(record, screens: screens, client: desktop.client).get())
    desktop.fullscreen = [a1]
    for _ in 0..<2 {
      #expect(!session.isRevealable(a1, desktop: desktop))
      _ = try session.showShown(desktop: desktop).get()
      #expect(writes == 0 && desktop.client.frames[a1] == frame)
      #expect(try desktop.store.load().hidden == [record])
    }
    desktop.fullscreen = []
    _ = try session.showShown(desktop: desktop).get()
    #expect(writes == 1 && desktop.client.frames[a1] == home[a1])
    #expect(try desktop.store.load().hidden.isEmpty && desktop.activated.isEmpty)
  }

  @Test func aLateWindowThatMayNotBeHiddenIsLeftAloneAndARefusedHideIsReported() throws {
    // b2 is fullscreen, or its app hidden by the user: it stays where it is, unrecorded.
    let desktop = ScriptedDesktop(ScriptedClient(home), screens: screens)
    desktop.unconcealable = [b2]
    var (session, _) = try relaunchWithLateOwner(desktop)
    #expect((try? session.showShown(desktop: desktop).get())?.concealed == [b1])
    try expectDesktop(
      session, desktop, model: session.model, shows: one, hidden: [b1], activated: [])

    // b1 refuses to move: the placement fails with the reason, nothing stays half hidden.
    let refusing = ScriptedDesktop(ScriptedClient(home), screens: screens)
    refusing.client.writes[b1] = 0
    (session, _) = try relaunchWithLateOwner(refusing)
    guard case .failure(.failed(let failure)) = session.showShown(desktop: refusing) else {
      Issue.record("a refused hide was not reported")
      return
    }
    #expect(failure.window == b1)
    try expectDesktop(
      session, refusing, model: session.model, shows: one, hidden: [], activated: [])
  }

  // MARK: Durable restore frames (#01)

  /// Watches each window's first move and notes the restore frame the file held for it then;
  /// a window moved with no record maps to nil.
  func watchFirstWrites(_ desktop: ScriptedDesktop) -> FirstWrites {
    let seen = FirstWrites()
    desktop.client.onWrite = { [unowned desktop] id in
      guard !seen.restores.keys.contains(id) else { return }
      let key = desktop.key(id)
      let record = try? desktop.store.load().hidden.first { $0.window == key }
      seen.restores[id] = .some(record?.restore)
    }
    return seen
  }

  /// a2 reads minimized while the switch is prepared (so it gets no restore frame), then is
  /// restored before its hide. The switch refuses without moving it; a retry prepares it.
  @Test func aWindowRestoredDuringPreparationIsNeverHiddenWithoutARecord() throws {
    var (session, desktop) = try start()
    let original = session.model
    let first = watchFirstWrites(desktop)
    desktop.client.minimizedAnswers[a2] = [true, false]
    var (_, rollback) = begin(.showSpace(two), &session)
    let refused = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = refused else {
      Issue.record("\(refused)")
      return
    }
    #expect(failure.window == a2 && failure.error == .unprepared && failure.stranded == [])
    #expect(first.restores[a1] == .some(home[a1]))
    #expect(!first.restores.keys.contains(a2) && !desktop.client.moved.contains(a2))
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])

    (_, rollback) = begin(.showSpace(two), &session)
    let retried = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect((try? retried.get()) != nil)
    #expect(first.restores[a2] == .some(home[a2]))
    var expected = original
    expected.focusSpace(two)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a1, a2], activated: [b1])
  }

  /// A window the user keeps minimized is left minimized and unrecorded; the switch commits.
  @Test func aUserMinimizedWindowStaysMinimizedThroughTheSwitch() throws {
    var (session, desktop) = try start()
    desktop.client.minimizedAnswers[a2] = [true]
    let (_, rollback) = begin(.showSpace(two), &session)
    let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect((try? result.get())?.concealed == [a1])
    #expect(!desktop.client.moved.contains(a2))
    var expected = rollback.model
    expected.focusSpace(two)
    try expectDesktop(session, desktop, model: expected, shows: two, hidden: [a1], activated: [b1])
  }

  /// The same refusal on a layout overflow hide, which runs without a model rollback.
  @Test func anOverflowHideNeedsARecordToo() throws {
    var (session, desktop) = try start()
    let first = watchFirstWrites(desktop)
    desktop.client.minimizedAnswers[a2] = [true, false]
    let pass = LayoutPass(
      space: try #require(session.model.space(one)), screen: screens[0].id, role: .builtIn,
      layout: .monocle,
      state: SpaceLayoutState(),
      input: LayoutInput(bounds: screens[0].visible, windows: [a1, a2], frames: home))
    let refusal = session.place(pass, desktop: desktop) { _ in Issue.record("applied on refusal") }
    guard case .failure(.failed(let failure)) = refusal else {
      throw RefusalMissing(result: "\(refusal)")
    }
    #expect(failure.window == a2 && failure.error == .unprepared)
    #expect(session.overflowed.isEmpty && session.placedFrames.isEmpty)
    #expect(!first.restores.keys.contains(a2) && session.concealer.concealed[a2] == nil)
    let hid = try session.place(pass, desktop: desktop) { _ in }.get()
    #expect(hid.concealed == [a2] && session.overflowed == [a2])
    #expect(first.restores[a2] == .some(home[a2]))
    try expectRevealAfterReload(a2, desktop)
  }

  // MARK: Uncertain hides on a retry (#02)

  /// a1 accepts its hide but stays put and stops answering, so neither the hide nor its
  /// rollback can be verified: the switch to two is refused with a1 visible and uncertain.
  func leaveA1Uncertain(_ session: inout SpaceSession, _ desktop: ScriptedDesktop) throws {
    desktop.client.ignoresMoves = [a1]
    desktop.client.blindAfterMove = [a1]
    let (_, rollback) = begin(.showSpace(two), &session)
    let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      throw RefusalMissing(result: "\(result)")
    }
    #expect(failure.window == a1 && failure.stranded == [a1])
    expectUncertainA1(session, desktop)
  }

  func heal(_ desktop: ScriptedDesktop) {
    desktop.client.ignoresMoves = []
    desktop.client.blindAfterMove = []
    desktop.client.frameTimeouts = []
  }

  /// a1 is recorded as uncertain with its first frame, once, in memory and in the file, and
  /// one still shows.
  func expectUncertainA1(
    _ session: SpaceSession, _ desktop: ScriptedDesktop,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let record = session.concealer.concealed[a1]
    #expect(record?.method == .unverified, sourceLocation: sourceLocation)
    #expect(record?.restore == home[a1], sourceLocation: sourceLocation)
    #expect(session.setup.visible[.builtIn] == one, sourceLocation: sourceLocation)
    let saved = try? desktop.store.load()
    #expect(saved?.shown == one.rawValue, sourceLocation: sourceLocation)
    let a1s = saved?.hidden.filter { $0.window.id == a1 } ?? []
    #expect(a1s.count == 1 && a1s.first?.restore == home[a1], sourceLocation: sourceLocation)
    #expect(a1s.first?.window == desktop.key(a1), sourceLocation: sourceLocation)
    #expect(a1s.first?.parked == nil, sourceLocation: sourceLocation)
  }

  /// What the file holds is enough for the next session to show `id` where it was.
  func expectRevealAfterReload(_ id: WindowID, _ desktop: ScriptedDesktop) throws {
    var next = Concealer()
    for record in try desktop.store.load().hidden {
      #expect((try? next.adopt(record, screens: screens, client: desktop.client).get()) == true)
    }
    #expect((try? next.reveal(id, screens: screens, client: desktop.client).get()) != nil)
    #expect(desktop.client.frames[id] == home[id] && next.concealed[id] == nil)
  }

  enum Retry: CaseIterable {
    case direct, focus, send, overflow, omittedOverflow, hiddenSelection
  }

  @Test(arguments: Retry.allCases)
  func uncertainHideRequiresKnownDesktopPlacement(_ retry: Retry) throws {
    var now = 0.0
    let gate = OwnerGate(clock: { now }, started: { _ in 1 })
    let client = ScriptedClient(home)
    let desktop = TestDesktop(GatedClient(client, gate: gate), screens: screens)
    var answer: Result<Bool, FrameError> = .success(true)
    var reads = 0
    desktop.placement = { id in
      guard id == a1 else { return .success(true) }
      return gate.ask(id.pid) {
        reads += 1
        return answer
      }
    }
    let overflow = retry == .overflow || retry == .omittedOverflow
    var session = SpaceSession(model: SpaceModel(configuration: config))
    session.model.adopt(a1, into: one, floating: !overflow)
    session.model.adopt(b1, into: overflow ? one : two)
    session.model.adopt(c1, into: three)
    session.model.focus(a1)
    session.setup.displaysChanged(displays, model: session.model, saved: config.mappings)
    _ = try session.showShown(desktop: desktop).get()
    let original = session
    client.ignoresMoves = [a1]
    client.blindAfterMove = [a1]
    let first = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = first else {
      throw RefusalMissing(result: "\(first)")
    }
    try #require(failure.stranded == [a1] && gate.cooling == [a1.pid])
    let saved = try desktop.store.load()
    let pending = RecoveryRecord(window: desktop.key(a1)!, restore: home[a1]!)
    try #require(saved.hidden.filter { $0.window.id == a1 } == [pending])
    client.ignoresMoves = []
    client.blindAfterMove = []
    client.frameTimeouts = []
    var writes: [WindowID] = []
    client.beforeWrite = { writes.append($0) }

    func attempt() throws -> TransitionResult {
      switch retry {
      case .direct: return session.show(two, raise: true, desktop: desktop)
      case .focus:
        guard case .switched(let result) = session.focus(b1, desktop: desktop) else {
          throw RefusalMissing(result: "focus did not switch")
        }
        return result
      case .send:
        let (_, rollback) = begin(.send(to: two, follow: false), &session)
        return session.send(
          a1, from: one, to: two, follow: false, rollback: rollback, desktop: desktop
        ).sent
      case .overflow, .omittedOverflow, .hiddenSelection:
        let (_, rollback) = begin(.focusWindow(b1), &session)
        let space = try #require(session.model.space(overflow ? one : two))
        let omit = retry == .omittedOverflow && answer != .success(true)
        let pass = LayoutPass(
          space: space, screen: screens[0].id, role: .builtIn, layout: .monocle,
          state: SpaceLayoutState(),
          input: LayoutInput(
            bounds: screens[0].visible, windows: omit ? [b1] : space.windows, frames: home))
        return session.place(pass, rollback: rollback, focus: .activate, desktop: desktop) { _ in }
      }
    }

    func refuse(_ error: FrameError, probes: Int) throws {
      let before = reads
      let result = try attempt()
      guard case .failure(.failed(let failed)) = result else {
        throw RefusalMissing(result: "\(result)")
      }
      #expect(failed.window == a1 && failed.step == .conceal && failed.stranded == [a1])
      #expect(failed.error == .frame(error) && reads == before + probes)
      #expect(session.model == original.model && session.setup == original.setup)
      #expect(session.overflowed.isEmpty && session.placedFrames.isEmpty)
      #expect(writes.isEmpty && desktop.activated.isEmpty && client.frames[a1] == home[a1])
      #expect(session.concealer.uncertain == [a1])
      #expect(try desktop.store.load() == saved)
    }
    now = 1
    answer = .failure(.rejected)
    try refuse(.unresponsive, probes: 0)
    now = OwnerGate.cooldown
    try refuse(.rejected, probes: 1)
    answer = .failure(.unresponsive)
    try refuse(.unresponsive, probes: 1)
    answer = .success(true)
    try refuse(.unresponsive, probes: 0)
    now += OwnerGate.cooldown
    #expect(try attempt().get().concealed == [a1])
    #expect(writes.filter { $0 == a1 } == [a1] && !writes.contains(c1))
    #expect(session.isShown(three) && session.concealer.uncertain.isEmpty)
    #expect(Concealer.exposure(client.frames[a1]!, on: screens) == 0)
    #expect(session.save(to: desktop))
    let records = try desktop.store.load().hidden.filter { $0.window.id == a1 }
    #expect(records.count == 1 && records.first?.restore == home[a1])
    #expect(records.first?.parked == client.frames[a1])
  }

  @Test(arguments: ["fullscreen", "hidden", "minimized"])
  func confirmedExclusionDoesNotBlockAnUncertainHide(_ exclusion: String) throws {
    var (session, desktop) = try start()
    try leaveA1Uncertain(&session, desktop)
    heal(desktop)
    if exclusion == "fullscreen" { desktop.fullscreen = [a1] }
    if exclusion == "hidden" { desktop.hiddenApps = [a1.pid] }
    if exclusion == "minimized" { desktop.client.minimized = [a1] }
    desktop.placement = { $0 == a1 ? .failure(.rejected) : .success(true) }
    let report = try session.show(two, raise: true, desktop: desktop).get()
    #expect(!report.concealed.contains(a1) && !desktop.client.moved.contains(a1))
    #expect(session.isShown(two) && session.concealer.uncertain == [a1])
    let records = try desktop.store.load().hidden.filter { $0.window.id == a1 }
    #expect(records == [RecoveryRecord(window: desktop.key(a1)!, restore: home[a1]!)])
  }

  /// (a) The uncertain window is still where it was: the retry hides it, keeping its frame.
  @Test func aRetryHidesAnUncertainWindowLeftShowing() throws {
    var (session, desktop) = try start()
    try leaveA1Uncertain(&session, desktop)
    heal(desktop)
    let (_, rollback) = begin(.showSpace(two), &session)
    let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect((try? result.get())?.concealed == [a1, a2])
    var expected = rollback.model
    expected.focusSpace(two)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a1, a2], activated: [b1])
    try expectRevealAfterReload(a1, desktop)
  }

  /// (b) The uncertain window did go off-screen: the retry verifies it there without moving it.
  @Test func aRetryVerifiesAnUncertainWindowThatWasParked() throws {
    var (session, desktop) = try start()
    try leaveA1Uncertain(&session, desktop)
    heal(desktop)
    let spot = try #require(Concealer.parkingSpots(for: home[a1]!, on: screens).first)
    desktop.client.frames[a1] = spot
    let moves = desktop.client.moved.count
    let (_, rollback) = begin(.showSpace(two), &session)
    let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect((try? result.get())?.concealed == [a1, a2])
    #expect(!desktop.client.moved.dropFirst(moves).contains(a1))
    #expect(session.concealer.concealed[a1]?.method == .parked(spot))
    var expected = rollback.model
    expected.focusSpace(two)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a1, a2], activated: [b1])
    try expectRevealAfterReload(a1, desktop)
  }

  mutating func addMonitorSpace() throws -> SpaceID {
    let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
    let four = try config.addSpace()
    var mapping = try #require(config.mapping(for: docked))
    mapping.assignments[four] = SpaceAssignment(role: .external(1), layout: .stack)
    config.setMapping(mapping, for: docked)
    return four
  }

  @Test mutating func aRefusedMonitorSwitchKeepsTheLaptopsReverifiedWindowShown() throws {
    let four = try addMonitorSpace()
    var (session, desktop) = try start()
    let d1 = w(40, 1)
    session.model.adopt(d1, into: four)
    let client = desktop.client
    client.frames[d1] = home[c1]
    _ = try session.showShown(desktop: desktop).get()
    let original = session.model
    let visible = session.setup.visible
    let frames = client.frames
    try leaveA1Uncertain(&session, desktop)
    heal(desktop)
    client.writes[d1] = 0
    let moves = client.moved.count
    let second = session.show(four, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = second else {
      throw RefusalMissing(result: "\(second)")
    }
    #expect(failure.window == d1 && failure.step == .reveal && failure.stranded.isEmpty)
    #expect(session.model == original && session.setup.visible == visible)
    #expect(desktop.activated.isEmpty && client.frames == frames)
    #expect(Array(client.moved.dropFirst(moves)) == [c1, c1])
    #expect(session.concealer.concealed[a1] == nil)
    let saved = try desktop.store.load()
    #expect(saved.shown == one.rawValue && saved.hidden.count == 3)
    #expect(Set(saved.hidden.map(\.window.id)) == [b1, b2, d1])
  }

  @Test(arguments: [false, true])
  mutating func aRefusedMonitorSwitchPreservesTheLaptopsScrollingStrip(hideMoved: Bool) throws {
    let four = try addMonitorSpace()
    var (session, desktop) = try start()
    let client = desktop.client
    let d1 = w(40, 1)
    session.model.adopt(d1, into: four)
    client.frames[d1] = home[c1]
    _ = try session.showShown(desktop: desktop).get()
    session.model.focus(a2)
    var input = LayoutInput(bounds: screens[0].visible, windows: [a1, a2], frames: client.frames)
    input.preferences.scrollingWidth = 90
    input.displayRight = true
    let pass = LayoutPass(
      space: try #require(session.model.space(one)), screen: screens[0].id, role: .builtIn,
      layout: .scrolling,
      state: SpaceLayoutState(), input: input)
    _ = try session.place(pass, desktop: desktop) { _ in
      var report = FrameReport()
      var applier = FrameApplier()
      applier.apply(pass.placed, current: client.frames, now: 0, client: client, report: &report)
    }.get()
    let strip = try #require(client.frames[a1])
    try #require(strip.minX < 0 && strip.maxX > 0 && !Concealer.isReachable(strip, on: screens))
    let original = session
    let frames = client.frames

    if !hideMoved { client.ignoresMoves = [a1] }
    client.blindAfterMove = [a1]
    let first = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let refusal)) = first else {
      throw RefusalMissing(result: "\(first)")
    }
    #expect(refusal.stranded == [a1] && session.concealer.uncertain == [a1])
    let saved = try desktop.store.load().hidden.filter { $0.window == desktop.key(a1) }
    #expect(saved.count == 1 && saved.first?.restore == strip && saved.first?.parked == nil)

    heal(desktop)
    client.writes[d1] = 0
    let moves = client.moved.count
    let second = session.show(four, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = second else {
      throw RefusalMissing(result: "\(second)")
    }
    #expect(failure.window == d1 && failure.stranded.isEmpty)
    let laptopMoves = client.moved.dropFirst(moves).filter { $0 == a1 || $0 == a2 }
    #expect(laptopMoves == (hideMoved ? [a1] : []))
    #expect(session.model == original.model && session.setup.visible == original.setup.visible)
    #expect(session.placedFrames == original.placedFrames && !session.overflowed.contains(a1))
    #expect(client.frames == frames && desktop.activated.isEmpty)
    #expect(session.concealer.concealed[a1] == nil)
    #expect(try !desktop.store.load().hidden.contains { $0.window == desktop.key(a1) })

    // A subsequent refusal after a successful hide must put the strip back, too.
    client.writes = [a2: 0]
    let third = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let rollback)) = third else {
      throw RefusalMissing(result: "\(third)")
    }
    #expect(rollback.window == a2 && rollback.stranded.isEmpty)
    #expect(client.frames == frames && session.concealer.concealed[a1] == nil)
  }

  @Test mutating func aRefusedMonitorSwitchKeepsTheLaptopsReverifiedWindowHidden() throws {
    let four = try addMonitorSpace()
    var (session, desktop) = try start()
    let original = session.model
    let client = desktop.client
    // b1 reveals, b2 refuses, then b1 parks but times out on both rollback reads.
    client.writes[b2] = 0
    client.onWrite = { [unowned client] id in
      if id == b1, client.frames[id] == home[id] { client.blindAfterMove = [id] }
    }
    let first = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let refusal)) = first else {
      throw RefusalMissing(result: "\(first)")
    }
    #expect(refusal.window == b2 && refusal.stranded == [b1])
    #expect(session.concealer.uncertain == [b1])
    let parked = try #require(client.frames[b1])
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])

    heal(desktop)
    client.writes = [c1: 0]
    let moves = client.moved.count
    let second = session.show(four, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = second else {
      throw RefusalMissing(result: "\(second)")
    }
    #expect(failure.window == c1 && failure.stranded.isEmpty)
    #expect(client.moved.count == moves)
    #expect(session.concealer.concealed[b1]?.method == .parked(parked))
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
    let saved = try desktop.store.load().hidden.filter { $0.window == desktop.key(b1) }
    #expect(saved.count == 1 && saved.first?.restore == home[b1])
    try expectRevealAfterReload(b1, desktop)
  }

  @Test func aRejectedRollbackHideKeepsTheIncomingWindowsOriginal() throws {
    var (session, desktop) = try start()
    let original = session.model
    desktop.client.writes = [b1: 1, b2: 0]
    let result = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      throw RefusalMissing(result: "\(result)")
    }
    #expect(failure.window == b2 && failure.stranded == [b1])
    #expect(session.model == original && desktop.client.frames[b1] == home[b1])
    #expect(session.concealer.uncertain == [b1])
    let records = try desktop.store.load().hidden.filter { $0.window == desktop.key(b1) }
    #expect(records.count == 1 && records.first?.restore == home[b1])
    #expect(records.first?.parked == nil)

    desktop.client.writes = [:]
    #expect(try session.showShown(desktop: desktop).get().concealed == [b1])
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
    try expectRevealAfterReload(b1, desktop)
  }

  @Test func aRejectedHideOfAShownWindowClearsItsVerifiedPutBack() throws {
    var (session, desktop) = try start()
    let original = session.model
    try leaveA1Uncertain(&session, desktop)
    heal(desktop)
    desktop.client.writes[a1] = 0
    let result = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      throw RefusalMissing(result: "\(result)")
    }
    #expect(failure.window == a1 && failure.stranded.isEmpty)
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
  }

  @Test(arguments: [false, true])
  func aClampedHideKeepsItsFirstFrameThroughARefusedRetry(send: Bool) throws {
    var (session, desktop) = try start()
    let original = session.model
    let client = desktop.client
    let clamped = CGRect(x: 400, y: 400, width: 600, height: 400)
    func attempt() -> TransitionResult {
      if !send { return session.show(two, raise: true, desktop: desktop) }
      let (_, rollback) = begin(.send(to: two, follow: false), &session)
      return session.send(
        a1, from: one, to: two, follow: false, rollback: rollback, desktop: desktop
      ).sent
    }

    client.clamped[a1] = clamped
    client.blindAfterMove = [a1]
    let first = attempt()
    guard case .failure(.failed(let refusal)) = first else {
      throw RefusalMissing(result: "\(first)")
    }
    #expect(refusal.stranded == [a1] && client.frames[a1] == clamped)
    expectUncertainA1(session, desktop)

    heal(desktop)
    client.clamped[a1] = nil
    client.writes[a1] = 0
    let second = attempt()
    guard case .failure(.failed(let failure)) = second else {
      throw RefusalMissing(result: "\(second)")
    }
    #expect(failure.window == a1 && failure.stranded == [a1])
    #expect(session.model == original && desktop.activated.isEmpty)
    #expect(client.frames[a1] == clamped && !client.moved.contains(c1))
    expectUncertainA1(session, desktop)

    client.writes[a1] = nil
    // The app now accepts every move, including put-back, but clamps them all.
    client.clamped[a1] = clamped
    let third = attempt()
    guard case .failure(.failed(let exhausted)) = third else {
      throw RefusalMissing(result: "\(third)")
    }
    #expect(exhausted.error == .noSafeSpot && exhausted.stranded == [a1])
    expectUncertainA1(session, desktop)

    client.clamped[a1] = nil
    let retry = try attempt().get()
    #expect(retry.concealed.contains(a1))
    #expect(Concealer.exposure(client.frames[a1]!, on: screens) == 0)
    try expectRevealAfterReload(a1, desktop)
  }

  @Test(arguments: [false, true])
  func aRestartBetweenClampedHideAndRetryKeepsTheFloatingWindowOriginal(send: Bool) throws {
    var model = SpaceModel(configuration: config)
    model.adopt(a1, into: one, floating: true)
    model.focus(a1)
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(displays, model: model, saved: config.mappings)
    let client = ScriptedClient(home)
    let desktop = ScriptedDesktop(client, screens: screens)
    func attempt() -> TransitionResult {
      if !send { return session.show(two, raise: true, desktop: desktop) }
      let (_, rollback) = begin(.send(to: two, follow: false), &session)
      return session.send(
        a1, from: one, to: two, follow: false, rollback: rollback, desktop: desktop
      ).sent
    }

    let clamped = CGRect(x: 400, y: 400, width: 600, height: 400)
    client.clamped[a1] = clamped
    client.blindAfterMove = [a1]
    let first = attempt()
    guard case .failure(.failed(let failure)) = first else {
      throw RefusalMissing(result: "\(first)")
    }
    #expect(failure.stranded == [a1] && client.frames[a1] == clamped)
    expectUncertainA1(session, desktop)
    heal(desktop)

    var recovery = Recovery(try desktop.store.load())
    var fresh = SpaceModel(configuration: config)
    let key = try #require(desktop.key(a1))
    try #require(recovery.place(a1, key: key, in: &fresh))
    fresh.focus(a1)
    session = SpaceSession(model: fresh)
    session.setup.displaysChanged(displays, model: fresh, saved: config.mappings)
    #expect(session.retryRecovery(&recovery, now: 0, settling: false, desktop: desktop))
    desktop.carried = recovery
    #expect(recovery.leftover.hidden.isEmpty)
    #expect(client.frames[a1] == clamped)
    #expect(session.save(to: desktop))
    expectUncertainA1(session, desktop)

    client.clamped[a1] = nil
    _ = try session.showShown(desktop: desktop).get()
    #expect(client.frames[a1] == home[a1] && session.concealer.concealed.isEmpty)
    #expect(try desktop.store.load().hidden.isEmpty)
    #expect(try attempt().get().concealed == [a1])
    #expect(Concealer.exposure(client.frames[a1]!, on: screens) == 0)
    try expectRevealAfterReload(a1, desktop)
  }

  @Test func aCarriedStackParkOnTheMonitorDoesNotBlockTheLaptop() throws {
    var (session, desktop) = try start()
    let member = w(40, 1)
    desktop.client.frames[member] = home[c1]
    session.model.adopt(member, into: three)
    session.model.group(c1, with: member)
    _ = try session.showShown(desktop: desktop).get()
    let saved = try desktop.store.load()
    let original = try #require(saved.hidden.first { $0.window.id == member })
    session.concealer.forget(member)
    var pending = RecoveryState()
    pending.hidden = [original]
    desktop.carried = Recovery(pending)
    desktop.client.unreadable = [member]
    let report = try session.show(two, raise: true, desktop: desktop).get()
    #expect(report.concealed == [a1, a2] && session.isShown(three))
    #expect(desktop.client.frames[member] == original.parked && desktop.activated == [b1])
    #expect(try desktop.store.load().hidden.filter { $0.window.id == member } == [original])
  }

  @Test func unhidingAnAppReflowsSkippedWindowsWithoutActivation() throws {
    var (session, desktop) = try start()
    let shown = w(a1.pid, 3)
    session.model.adopt(shown, into: three)
    desktop.client.frames[shown] = home[c1]
    session.reflows.arranged(one, [a1, a2])
    session.reflows.arranged(three, [c1])
    desktop.hiddenApps = [a1.pid]
    _ = try session.show(two, raise: false, desktop: desktop).get()
    #expect(desktop.isAppHidden(a1.pid) && session.concealer.concealed.isEmpty)
    #expect(desktop.client.frames[a1] == home[a1] && desktop.client.frames[a2] == home[a2])

    desktop.hiddenApps = []
    var scheduled = 0
    for window in [a1, a2, shown] {
      try #require(session.needsAppVisibilityCheck(window))
      let space = try #require(session.model.spaceID(containing: window))
      let eligible = desktop.canRecordHide(window) && session.isRevealable(window, desktop: desktop)
      let visible = session.isShown(space)
      if session.reflows.note(
        window, in: space, eligible: eligible, shown: visible, settling: false)
      {
        scheduled += 1
      }
    }
    #expect(scheduled == 1 && session.reflows.take(settling: false) == [one, three])
    #expect(try session.showShown(desktop: desktop).get().concealed == [a1, a2])
    let records = try desktop.store.load().hidden
    #expect(records.count == 2)
    for id in [a1, a2] {
      let record = try #require(records.first { $0.window == desktop.key(id) })
      #expect(record.restore == home[id] && record.parked == desktop.client.frames[id])
      #expect(Concealer.exposure(try #require(record.parked), on: screens) == 0)
    }
    let space = try #require(session.model.space(three))
    let pass = LayoutPass(
      space: space, screen: screens[1].id, role: .external(1), layout: .stack,
      state: SpaceLayoutState(),
      input: LayoutInput(bounds: screens[1].visible, windows: space.windows))
    _ = try session.place(pass, desktop: desktop) { _ in }.get()
    #expect(session.placedFrames[three]?.map(\.window) == [c1, shown])
    #expect(!session.needsAppVisibilityCheck(shown) && desktop.activated.isEmpty)
  }

  @Test func placementSkipsAnUnverifiedHiddenWindowUntilTakeover() throws {
    var (session, desktop) = try start()
    let client = desktop.client
    client.unreadable = [b1]
    var recovery = Recovery()
    let kept = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &session.concealer, screens: screens,
      client: client)
    try #require(kept == [b1] && session.save(to: desktop))
    recovery = Recovery(try desktop.store.load())
    let original = RecoveryRecord(window: desktop.key(b1)!, restore: home[b1]!)
    try #require(recovery.leftover.hidden == [original])
    var model = SpaceModel(configuration: config)
    for id in all { try #require(recovery.place(id, key: desktop.key(id)!, in: &model)) }
    model.focus(a1)
    session = SpaceSession(model: model)
    session.setup.displaysChanged(displays, model: model, saved: config.mappings)
    #expect(!session.retryRecovery(&recovery, now: 0, settling: false, desktop: desktop))
    desktop.carried = recovery
    let writes = desktop.written.count
    let moves = client.moved.count
    #expect(try session.showShown(desktop: desktop).get().concealed == [b2])
    let newcomer = w(40, 1)
    client.frames[newcomer] = home[a1]
    session.model.adopt(newcomer, into: one)
    _ = try session.showShown(desktop: desktop).get()
    let space = try #require(session.model.space(one))
    let pass = LayoutPass(
      space: space, screen: screens[0].id, role: .builtIn, layout: .stack,
      state: SpaceLayoutState(),
      input: LayoutInput(bounds: screens[0].visible, windows: space.windows))
    _ = try session.place(pass, desktop: desktop) { _ in
      var applier = FrameApplier()
      var report = FrameReport()
      applier.apply(pass.placed, current: client.frames, now: 0, client: client, report: &report)
    }.get()
    #expect(client.moved.contains(newcomer) && !client.moved.dropFirst(moves).contains(b1))
    for state in desktop.written.dropFirst(writes) {
      #expect(state.hidden.filter { $0.window == original.window } == [original])
    }

    client.unreadable = []
    #expect(session.retryRecovery(&recovery, now: 4, settling: false, desktop: desktop))
    desktop.carried = recovery
    #expect(recovery.leftover.hidden.isEmpty)
    _ = try session.showShown(desktop: desktop).get()
    let records = try desktop.store.load().hidden.filter { $0.window == original.window }
    #expect(records.count == 1 && records.first?.restore == original.restore)
    #expect(records.first?.parked == client.frames[b1] && desktop.activated.isEmpty)
  }

  @Test(arguments: [false, true])
  func aRetryWaitsForThePendingHideToTransferAfterRestart(send: Bool) throws {
    var (session, desktop) = try start()
    session.model.setFloating(a1, true)
    let client = desktop.client
    func attempt() -> TransitionResult {
      if !send { return session.show(two, raise: true, desktop: desktop) }
      let (_, rollback) = begin(.send(to: two, follow: false), &session)
      return session.send(
        a1, from: one, to: two, follow: false, rollback: rollback, desktop: desktop
      ).sent
    }

    client.ignoresMoves = [a1]
    client.blindAfterMove = [a1]
    let first = attempt()
    guard case .failure(.failed(let failure)) = first else {
      throw RefusalMissing(result: "\(first)")
    }
    #expect(failure.stranded == [a1])
    expectUncertainA1(session, desktop)
    heal(desktop)

    var recovery = Recovery(try desktop.store.load())
    var fresh = SpaceModel(configuration: config)
    for id in all { try #require(recovery.place(id, key: desktop.key(id)!, in: &fresh)) }
    fresh.focus(a1)
    session = SpaceSession(model: fresh)
    session.setup.displaysChanged(displays, model: fresh, saved: config.mappings)
    func takeover(_ now: Double) -> [WindowID: Bool] {
      let taken = recovery.retry(
        live: { desktop.key($0.id) == $0 }, now: now, concealer: &session.concealer,
        screens: screens, client: client)
      desktop.carried = recovery
      return taken
    }
    client.minimizedRejected = [a1]
    #expect(takeover(0) == [b1: true, b2: true])
    _ = try session.showShown(desktop: desktop).get()
    client.minimizedRejected = []
    #expect(takeover(1).isEmpty)
    let saved = try desktop.store.load()
    let moves = client.moved
    let setup = session.setup
    let second = attempt()
    guard case .failure(.failed(let pending)) = second else {
      throw RefusalMissing(result: "\(second)")
    }
    #expect(pending.window == a1 && pending.stranded == [a1])
    #expect(pending.error == .awaitingRecovery)
    #expect(session.model == fresh && session.setup == setup)
    #expect(client.frames[a1] == home[a1] && client.moved == moves && desktop.activated.isEmpty)
    #expect(try desktop.store.load() == saved)
    let original = RecoveryRecord(window: desktop.key(a1)!, restore: home[a1]!)
    #expect(recovery.leftover.hidden == [original])

    #expect(takeover(4) == [a1: false])
    #expect(try attempt().get().concealed.contains(a1))
    #expect(Concealer.exposure(client.frames[a1]!, on: screens) == 0)
    try expectRevealAfterReload(a1, desktop)
  }

  @Test func deferredHidesBlockOnlyTransitionsThatNeedTheWindow() throws {
    var (session, desktop) = try start()
    let original = session.model
    let saved = try desktop.store.load()
    let key = try #require(desktop.key(a1))
    var carried = RecoveryState()
    carried.hidden = [RecoveryRecord(window: key, restore: home[a1]!)]
    desktop.carried = Recovery(carried)
    guard case .switched(.failure(.failed(let failure))) = session.focus(b1, desktop: desktop)
    else {
      Issue.record("focus committed without hiding the outgoing window")
      return
    }
    #expect(failure.stranded == [a1] && session.model == original)

    // Exercise both an explicit overflow and the observer's filtered layout input.
    for members in [[a1, a2], [a2]] {
      let (_, rollback) = begin(.focusWindow(a2), &session)
      let pass = LayoutPass(
        space: try #require(session.model.space(one)), screen: screens[0].id, role: .builtIn,
        layout: .monocle,
        state: SpaceLayoutState(),
        input: LayoutInput(bounds: screens[0].visible, windows: members, frames: home))
      let result = session.place(pass, rollback: rollback, focus: .activate, desktop: desktop) {
        _ in
        Issue.record("applied an unverified overflow")
      }
      guard case .failure(.failed(let pending)) = result else {
        throw RefusalMissing(result: "\(result)")
      }
      #expect(pending.stranded == [a1] && session.model == original)
      #expect(session.overflowed.isEmpty && session.placedFrames.isEmpty)
    }
    #expect(desktop.activated.isEmpty && desktop.client.frames[a1] == home[a1])

    // A healthy sibling of the same owner can still be sent independently.
    session.model.focus(a2)
    let (_, rollback) = begin(.send(to: two, follow: false), &session)
    let sent = session.send(
      a2, from: one, to: two, follow: false, rollback: rollback, desktop: desktop)
    #expect(try sent.sent.get().concealed == [a2])
    #expect(try desktop.store.load().hidden.count == saved.hidden.count + 2)
    #expect(desktop.client.frames[a1] == home[a1] && !desktop.client.moved.contains(c1))
  }

  @Test func aDeferredMonitorHideDoesNotBlockTheLaptop() throws {
    var (session, desktop) = try start()
    let original = session.setup
    var carried = RecoveryState()
    carried.hidden = [RecoveryRecord(window: desktop.key(c1)!, restore: home[c1]!)]
    desktop.carried = Recovery(carried)
    let move = session.moveSpace(toDisplayOf: three, desktop: desktop)
    guard case .failure(.failed(let failure)) = move else {
      throw RefusalMissing(result: "\(move)")
    }
    #expect(failure.stranded == [c1] && session.setup == original)
    #expect(try session.show(two, raise: true, desktop: desktop).get().concealed == [a1, a2])
    #expect(!desktop.client.moved.contains(c1) && session.isShown(three))
    #expect(try desktop.store.load().hidden.contains(carried.hidden[0]))
  }

  @Test func aDeferredHideMatchesOnlyTheLiveWindowOnThisDesktop() throws {
    var (session, desktop) = try start()
    var carried = RecoveryState()
    let reused = WindowKey(pid: a2.pid, started: 2, number: a2.number)
    carried.hidden = [
      RecoveryRecord(window: desktop.key(a1)!, restore: home[a1]!),
      RecoveryRecord(window: reused, restore: home[a2]!),
    ]
    desktop.carried = Recovery(carried)
    desktop.fullscreen = [a1]
    let result = try session.show(two, raise: true, desktop: desktop).get()
    #expect(result.concealed == [a2] && desktop.client.frames[a1] == home[a1])
    let records = try desktop.store.load().hidden
    #expect(records.contains(carried.hidden[0]) && records.contains(carried.hidden[1]))
    #expect(records.contains { $0.window == desktop.key(a2) && $0.parked != nil })
  }

  @Test func aClampedRollbackOfAReverifiedParkKeepsTheOriginal() throws {
    var (session, desktop) = try start()
    let client = desktop.client
    client.blindAfterMove = [a1]
    _ = session.show(two, raise: true, desktop: desktop)
    expectUncertainA1(session, desktop)
    heal(desktop)
    client.writes[a2] = 0
    client.clamped[a1] = CGRect(x: 400, y: 400, width: 600, height: 400)
    let second = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = second else {
      throw RefusalMissing(result: "\(second)")
    }
    #expect(failure.window == a2 && failure.stranded == [a1])
    #expect(client.frames[a1] == client.clamped[a1])
    expectUncertainA1(session, desktop)

    client.clamped[a1] = nil
    _ = try session.showShown(desktop: desktop).get()
    #expect(client.frames[a1] == home[a1] && session.concealer.concealed[a1] == nil)
  }

  @Test(arguments: [false, true])
  func aRefusedRetryRestoresAReverifiedWindowOfTheShownSpace(readTimesOut: Bool) throws {
    var (session, desktop) = try start()
    let original = session.model
    desktop.client.blindAfterMove = [a1]
    let first = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let refusal)) = first else {
      throw RefusalMissing(result: "\(first)")
    }
    #expect(refusal.stranded == [a1])
    expectUncertainA1(session, desktop)
    let parked = try #require(desktop.client.frames[a1])
    #expect(Concealer.exposure(parked, on: screens) == 0)
    desktop.client.frameTimeouts = []
    if !readTimesOut { desktop.client.blindAfterMove = [] }
    desktop.client.writes[a2] = 0
    let second = session.show(two, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = second else {
      throw RefusalMissing(result: "\(second)")
    }
    #expect(failure.window == a2 && failure.stranded == (readTimesOut ? [a1] : []))
    guard readTimesOut else {
      try expectDesktop(
        session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
      return
    }

    // Rollback moved a1 home but could not confirm it. The earlier park is stale.
    #expect(desktop.client.frames[a1] == home[a1] && session.model == original)
    #expect(desktop.activated.isEmpty)
    expectUncertainA1(session, desktop)
    heal(desktop)
    desktop.client.writes[a2] = nil
    let retry = try session.show(two, raise: true, desktop: desktop).get()
    #expect(retry.concealed == [a1, a2])
    var expected = original
    expected.focusSpace(two)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a1, a2], activated: [b1])
    try expectRevealAfterReload(a1, desktop)
  }

  @Test func restoringAUserMinimizedWindowRetriesItsUncertainHide() throws {
    var (session, desktop) = try start()
    try leaveA1Uncertain(&session, desktop)
    heal(desktop)
    let client = desktop.client
    client.minimized = [a1]
    _ = try session.show(two, raise: true, desktop: desktop).get()
    #expect(client.minimized == [a1] && !client.moved.contains(a1))
    #expect(!session.isShown(one) && session.concealer.uncertain == [a1])

    client.minimized = []
    try #require(session.isRevealable(a1, desktop: desktop))
    client.writes[a1] = 0
    #expect(throws: ConcealError.frame(.rejected)) {
      try session.concealer.repark(a1, screens: screens, client: client).get()
    }
    #expect(session.save(to: desktop))
    let saved = try desktop.store.load().hidden.filter { $0.window.id == a1 }
    #expect(saved == [RecoveryRecord(window: desktop.key(a1)!, restore: home[a1]!)])
    #expect(session.concealer.uncertain == [a1] && client.frames[a1] == home[a1])

    client.writes[a1] = nil
    try session.concealer.repark(a1, screens: screens, client: client).get()
    #expect(session.save(to: desktop))
    #expect(session.isShown(two) && session.concealer.uncertain.isEmpty)
    #expect(Concealer.exposure(client.frames[a1]!, on: screens) == 0)
    try expectRevealAfterReload(a1, desktop)
  }

  @Test func aFailedReparkCannotCertifyAVisibleWindowAsHidden() throws {
    var (session, desktop) = try start()
    let original = session.model
    let client = desktop.client
    client.frames[b1] = home[b1]?.offsetBy(dx: 50, dy: 0)
    client.writes[b1] = 0
    #expect(throws: ConcealError.self) {
      try session.concealer.repark(b1, screens: screens, client: client).get()
    }
    client.writes[b1] = nil
    let retry = try session.showShown(desktop: desktop).get()
    #expect(retry.concealed == [b1])
    try expectDesktop(
      session, desktop, model: original, shows: one, hidden: [b1, b2], activated: [])
    try expectRevealAfterReload(b1, desktop)
  }

  /// (c) The window keeps failing: every retry refuses and reports it, nothing else moves, and
  /// its first frame survives until a retry succeeds.
  @Test func aRetryRefusesWhileTheWindowStaysUncertain() throws {
    var (session, desktop) = try start()
    let original = session.model
    try leaveA1Uncertain(&session, desktop)
    let moves = desktop.client.moved.count
    for _ in 0..<2 {
      let (_, rollback) = begin(.showSpace(two), &session)
      let result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
      guard case .failure(.failed(let failure)) = result else {
        Issue.record("\(result)")
        return
      }
      #expect(failure.window == a1 && failure.stranded == [a1])
      #expect(session.model == original && desktop.client.moved.count == moves)
      expectUncertainA1(session, desktop)
    }
    heal(desktop)
    let (_, rollback) = begin(.showSpace(two), &session)
    let healed = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    #expect((try? healed.get()) != nil)
    var expected = original
    expected.focusSpace(two)
    try expectDesktop(
      session, desktop, model: expected, shows: two, hidden: [a1, a2], activated: [b1])
    try expectRevealAfterReload(a1, desktop)
  }

  @Test func movingASpaceCannotOmitAnUnreadableUncertainTile() throws {
    var (session, desktop) = try start()
    let old = session.setup
    try leaveA1Uncertain(&session, desktop)
    heal(desktop)
    desktop.client.minimizedRejected = [a1]
    let result = session.moveSpace(toDisplayOf: three, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      throw RefusalMissing(result: "\(result)")
    }
    #expect(failure.window == a1 && failure.stranded == [a1])
    #expect(session.setup == old && desktop.activated.isEmpty)
    expectUncertainA1(session, desktop)
    desktop.client.minimizedRejected = []
    _ = try session.moveSpace(toDisplayOf: three, desktop: desktop).get()
    #expect(session.concealer.concealed[a1] == nil)
    let frame = try #require(desktop.client.frames[a1])
    #expect(screens[1].visible.contains(frame))
  }

  @Test func aRefusedDisplayMoveReturnsARepairedWindowToItsOriginalTile() throws {
    var (session, desktop) = try start()
    let original = session.model
    try leaveA1Uncertain(&session, desktop)
    heal(desktop)
    desktop.client.writes[a2] = 0
    let result = session.moveSpace(toDisplayOf: three, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      throw RefusalMissing(result: "\(result)")
    }
    #expect(failure.window == a2 && failure.stranded.isEmpty)
    #expect(desktop.client.moved.contains(a1))
    #expect(desktop.client.frames[a1] == home[a1] && desktop.client.frames[c1] == home[c1])
    #expect(session.model == original && session.setup.visible[.builtIn] == one)
    #expect(session.concealer.concealed[a1] == nil)
    #expect(try !desktop.store.load().hidden.contains { $0.window.id == a1 })
  }

  @Test func aRefusedDisplayMoveReparksPreviouslyOverflowedWindows() throws {
    var (session, desktop) = try start()
    let pass = LayoutPass(
      space: try #require(session.model.space(one)), screen: screens[0].id, role: .builtIn,
      layout: .monocle,
      state: SpaceLayoutState(),
      input: LayoutInput(bounds: screens[0].visible, windows: [a1, a2], frames: home))
    _ = try session.place(pass, desktop: desktop) { _ in }.get()
    let moves = desktop.client.moved.count
    desktop.client.writes[a1] = 0
    let result = session.moveSpace(toDisplayOf: three, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      throw RefusalMissing(result: "\(result)")
    }
    #expect(failure.window == a1 && failure.stranded.isEmpty)
    #expect(desktop.client.moved.dropFirst(moves).contains(a2))
    #expect(session.overflowed == [a2] && session.setup.visible[.builtIn] == one)
    let parked = try #require(desktop.client.frames[a2])
    #expect(Concealer.exposure(parked, on: screens) == 0)
    try expectRevealAfterReload(a2, desktop)
  }

  @Test func movingASpaceRetriesTheDisplacedSpacesUncertainHide() throws {
    var (session, desktop) = try start()
    let old = session.setup
    desktop.client.ignoresMoves = [c1]
    desktop.client.blindAfterMove = [c1]
    for _ in 0..<2 {
      let result = session.moveSpace(toDisplayOf: three, desktop: desktop)
      guard case .failure(.failed(let failure)) = result else {
        throw RefusalMissing(result: "\(result)")
      }
      #expect(failure.window == c1 && failure.stranded == [c1])
      #expect(session.setup == old && desktop.activated.isEmpty)
      #expect(desktop.client.frames[c1] == home[c1])
    }
    heal(desktop)
    let report = try session.moveSpace(toDisplayOf: three, desktop: desktop).get()
    #expect(report.concealed == [c1])
    try expectRevealAfterReload(c1, desktop)
  }

  /// Sending the uncertain window refuses while it keeps failing and hides it, with its first
  /// frame, once it answers.
  @Test func aSendRetriesAnUncertainWindowToo() throws {
    var (session, desktop) = try start()
    let original = session.model
    try leaveA1Uncertain(&session, desktop)
    var (_, rollback) = begin(.send(to: two, follow: false), &session)
    let (refused, _) = session.send(
      a1, from: one, to: two, follow: false, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = refused else {
      Issue.record("\(refused)")
      return
    }
    #expect(failure.window == a1 && failure.stranded == [a1])
    #expect(session.model == original)
    expectUncertainA1(session, desktop)

    heal(desktop)
    (_, rollback) = begin(.send(to: two, follow: false), &session)
    let (sent, _) = session.send(
      a1, from: one, to: two, follow: false, rollback: rollback, desktop: desktop)
    #expect((try? sent.get())?.concealed == [a1])
    var expected = original
    _ = WindowActions.plan(.send(to: two, follow: false), model: &expected, context: .init())
    expected.focus(a2)
    #expect(session.model.previousWindow == a1)
    try expectDesktop(
      session, desktop, model: expected, shows: one, hidden: [a1, b1, b2], activated: [a2],
      tiled: [a2])
    try expectRevealAfterReload(a1, desktop)
  }
}

final class FirstWrites {
  var restores: [WindowID: CGRect?] = [:]
}

private struct RefusalMissing: Error {
  let result: String
}
