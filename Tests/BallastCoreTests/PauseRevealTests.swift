import BallastCore
import CoreGraphics
import Testing

private let a = WindowID(pid: 20, number: 1)
private let b = WindowID(pid: 20, number: 2)
private let c = WindowID(pid: 30, number: 3)
private let home = CGRect(x: 100, y: 100, width: 800, height: 600)

private func area(_ x: CGFloat, _ w: CGFloat, _ h: CGFloat) -> ScreenArea {
  let cocoa = CGRect(x: x, y: -h, width: w, height: h)
  return ScreenArea(id: 1, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let laptop = area(0, 1512, 982)
private func saved(_ records: [RecoveryRecord]) -> RecoveryState {
  var state = RecoveryState()
  state.hidden = records
  return state
}

private func key(_ id: WindowID) -> WindowKey {
  WindowKey(pid: id.pid, started: 1000, number: id.number)
}

private final class Client: ConcealClient {
  var frames: [WindowID: CGRect]
  var minimized: Set<WindowID> = []
  var failing: Set<WindowID> = []
  var interruptResize: WindowID?
  var touched: [WindowID] = []

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    failing.contains(window) ? .failure(.unresponsive) : .success(frames[window]!)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    touched.append(window)
    if window == interruptResize, target.size != current.size {
      frames[window] = CGRect(origin: target.origin, size: current.size)
      interruptResize = nil
      return .failure(.unresponsive)
    }
    frames[window] = target
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    failing.contains(window) ? .failure(.unresponsive) : .success(minimized.contains(window))
  }

  func unminimize(_ window: WindowID) -> Result<Void, FrameError> {
    touched.append(window)
    minimized.remove(window)
    return .success(())
  }
}

private func parked(_ ids: [WindowID], client: Client) -> Concealer {
  var concealer = Concealer()
  for id in ids { _ = concealer.conceal(id, screens: [laptop], client: client) }
  return concealer
}

private func pause(
  _ recovery: inout Recovery, _ concealer: inout Concealer, client: Client,
  live: Bool = true, hiddenApps: Set<Int32> = [], screens: [ScreenArea] = [laptop]
) -> [WindowID] {
  recovery.revealForPause(
    live: { _ in live }, concealer: &concealer, appHidden: { hiddenApps.contains($0.pid) },
    screens: screens, client: client)
}

@Suite struct PauseRevealTests {
  private let display = DisplayDescriptor(
    id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982))

  private func shownSession() -> SpaceSession {
    var model = SpaceModel(names: ["One"])
    for id in [a, b, c] { model.adopt(id) }
    model.focus(b)
    var session = SpaceSession(model: model)
    session.setup.displaysChanged([display], model: model, saved: [:])
    return session
  }

  enum Stop: CaseIterable {
    case pause, quit, update

    func restore(
      _ session: inout SpaceSession, motion: inout FrameApplier, desktop: some SpaceDesktop
    ) throws -> [WindowID] {
      if self == .quit {
        try #require(QuitRestoration(access: true, observing: true, paused: false) == .active)
      }
      try #require(
        session.prepareForRestore(
          motion: &motion, dragging: nil, desktop: desktop, motionIsCurrent: { true },
          invalidate: {}))
      var recovery = Recovery()
      switch self {
      case .pause:
        return recovery.revealForPause(
          live: { _ in true }, concealer: &session.concealer, appHidden: { _ in false },
          screens: desktop.screens, client: desktop.client)
      case .quit:
        return recovery.revealAll(
          live: { _ in true }, now: 0, concealer: &session.concealer, unminimizable: { _ in true },
          screens: desktop.screens, client: desktop.client)
      case .update:
        return recovery.revealForUpdate(
          live: { _ in true }, now: 0, concealer: &session.concealer, unminimizable: { _ in true },
          screens: desktop.screens, client: desktop.client)
      }
    }
  }

  @Test(arguments: Stop.allCases, [70, 98, 1494])
  func stoppingBringsBothStripsBackAtColumnSize(stop: Stop, width: Int) throws {
    var session = shownSession()
    let space = try #require(session.model.spaces.first)
    let client = ScriptedClient([a: home, b: home, c: home])
    let desktop = ScriptedDesktop(client, screens: [laptop])
    var motion = FrameApplier()
    func tile() throws {
      var input = LayoutInput(bounds: laptop.visible, gap: 8, outerGap: 0, windows: space.windows)
      input.preferences.scrollingWidth = min(98, width)
      let key = LayoutKey(space: space.id, screen: 1)
      var state = session.layoutStates[key] ?? SpaceLayoutState(layout: .scrolling)
      if width == 1494, session.layoutStates[key] == nil {
        let row = ScrollingLayout.arrange(input, focus: b)
        let middle = try #require(row.tiles.first { $0.window == b })
        state.resize(b, axis: .columns, by: 1494 - middle.frame.width, in: &input)
      }
      let pass = LayoutPass(
        space: space, screen: 1, layout: .scrolling, state: state, input: input)
      var report = FrameReport()
      _ = try session.place(pass, desktop: desktop) { _ in
        motion.apply(pass.placed, current: client.frames, now: 0, client: client, report: &report)
      }.get()
    }
    try tile()
    let before = client.frames
    for id in [a, c] {
      let frame = try #require(before[id])
      #expect(!Concealer.isReachable(frame, on: [laptop]))
      let strip = frame.intersection(laptop.frame).width
      #expect(strip > 0)
      if width == 1494 { #expect(strip == 1) }
    }
    #expect(session.concealer.concealed.isEmpty)
    let kept = try stop.restore(&session, motion: &motion, desktop: desktop)
    #expect(kept.isEmpty)
    for id in [a, b, c] {
      let frame = try #require(client.frames[id])
      #expect(Concealer.isReachable(frame, on: [laptop]))
      #expect(frame.size == before[id]?.size)
    }
    #expect(client.frames[b] == before[b])
    if stop == .pause {
      #expect(session.resume(focused: b, displays: [display], saved: [:], desktop: desktop) == [])
      try tile()
      #expect(client.frames == before)
      #expect(session.model.spaces == [space])
    }
  }

  @Test(arguments: Stop.allCases, [false, true])
  func interruptedResizeCanLeaveOnlyTheIntermediateFrameOffscreen(
    stop: Stop, recovered: Bool
  ) throws {
    var session = shownSession()
    let space = try #require(session.model.spaces.first)
    let start = CGRect(x: 100, y: 100, width: 500, height: 600)
    let base = Client([a: start, b: home, c: home])
    base.interruptResize = a
    var now = 0.0
    let client = GatedClient(base, gate: OwnerGate(clock: { now }))
    let desktop = TestDesktop(client, screens: [laptop])
    var motion = FrameApplier()
    var report = FrameReport()
    let current = motion.read(space.windows, client: client, report: &report)
    let input = LayoutInput(
      bounds: laptop.visible, gap: 8, outerGap: 8, windows: space.windows, frames: current)
    let pass = LayoutPass(
      space: space, screen: 1, layout: .scrolling, state: .init(layout: .scrolling), input: input)
    _ = try session.place(pass, desktop: desktop) { _ in
      _ = motion.apply(
        pass, current: current, now: now, client: client, report: &report, animated: false)
    }.get()
    let target = try #require(pass.placed.first { $0.window == a })
    let partial = try #require(base.frames[a])
    try #require(report.outcomes[a] == .failed(.unresponsive))
    #expect(motion.applied(a) == nil)
    #expect(Concealer.isReachable(start, on: [laptop]))
    #expect(Concealer.isReachable(target.frame, on: [laptop]))
    #expect(!Concealer.isReachable(partial, on: [laptop]))

    if recovered { now = OwnerGate.cooldown + 0.01 }
    let kept = try stop.restore(&session, motion: &motion, desktop: desktop)
    #expect(session.save(to: desktop))
    let saved = try desktop.store.load().hidden.map(\.window.id)
    if recovered {
      let restored = try #require(base.frames[a])
      #expect(Concealer.isReachable(restored, on: [laptop]) && restored.size == start.size)
      #expect(kept.isEmpty && saved.isEmpty)
    } else {
      #expect(kept == [a] && saved == [a])
      #expect(base.frames[a] == partial)
    }
  }

  @Test(arguments: Stop.allCases, [false, true])
  func skippedPassKeepsAnUnverifiedStrip(stop: Stop, recovered: Bool) throws {
    try checkSkippedPass(stop: stop, recovered: recovered, afterReveal: false)
  }

  @Test(arguments: Stop.allCases, [false, true])
  func skippedPassKeepsAStripWhenTheReadAfterRevealTimesOut(stop: Stop, recovered: Bool) throws {
    try checkSkippedPass(stop: stop, recovered: recovered, afterReveal: true)
  }

  private func checkSkippedPass(stop: Stop, recovered: Bool, afterReveal: Bool) throws {
    var session = shownSession()
    let spaceID = session.model.focusedSpace
    let base = ScriptedClient([a: home, b: home, c: home])
    var now = 0.0
    let client = GatedClient(base, gate: OwnerGate(clock: { now }))
    let desktop = TestDesktop(client, screens: [laptop])
    var motion = FrameApplier()
    func tile() throws -> FrameOutcome? {
      let space = try #require(session.model.space(spaceID))
      let hidden = session.concealer.concealed
      var report = FrameReport()
      var current = motion.read(
        space.windows.filter { hidden[$0] == nil }, client: client, report: &report)
      for id in space.windows
      where hidden[id] != nil && session.isRevealable(id, desktop: desktop) {
        current[id] = hidden[id]?.restore
      }
      var input = LayoutInput(
        bounds: laptop.visible, gap: 8, outerGap: 0,
        windows: space.windows.filter { current[$0] != nil }, frames: current)
      input.preferences.scrollingWidth = 70
      let key = LayoutKey(space: space.id, screen: 1)
      let pass = LayoutPass(
        space: space, screen: 1, layout: .scrolling,
        state: session.layoutStates[key] ?? .init(layout: .scrolling), input: input,
        motion: motion, reads: report)
      _ = try session.place(pass, desktop: desktop) { revealed in
        for id in revealed {
          if id == c { base.frameTimeouts.insert(c) }
          current[id] = try? client.frame(of: id).get()
        }
        _ = motion.apply(
          pass, current: current, now: now, client: client, report: &report, animated: false)
      }.get()
      return report.outcomes[c]
    }

    if afterReveal {
      session.model.focus(a)
      _ = try tile()
      try #require(session.overflowed.contains(c) && session.concealer.concealed[c] != nil)
      session.model.focus(b)
    } else {
      base.blindAfterMove = [c]
    }
    let outcome = try tile()
    if !afterReveal { #expect(outcome == .failed(.unresponsive)) }
    try #require(session.concealer.concealed[c] == nil && !client.isAvailable(c.pid))
    let strip = try #require(base.frames[c])
    #expect(!Concealer.isReachable(strip, on: [laptop]))
    now = 1
    #expect(try tile() == .failed(.unresponsive))
    #expect(motion.applied(c) == nil)
    #expect(session.placedFrames[spaceID]?.contains { $0.window == c } == false)
    if recovered {
      now = OwnerGate.cooldown + 0.01
      base.frameTimeouts = []
      base.blindAfterMove = []
    }
    let kept = try stop.restore(&session, motion: &motion, desktop: desktop)
    #expect(session.save(to: desktop))
    let saved = try desktop.store.load().hidden.map(\.window.id)
    if recovered {
      let restored = try #require(base.frames[c])
      #expect(Concealer.isReachable(restored, on: [laptop]) && restored.size == strip.size)
      #expect(kept.isEmpty && saved.isEmpty)
    } else {
      #expect(kept == [c] && saved == [c])
      #expect(base.frames[c] == strip)
    }
  }

  @Test func freshFramesAndClosedWindowsSupersedeFailedMoves() throws {
    var session = shownSession()
    let client = ScriptedClient([a: home, b: home, c: home])
    let desktop = ScriptedDesktop(client, screens: [laptop])
    var motion = FrameApplier()
    var report = FrameReport()
    let strip = home.offsetBy(dx: -899, dy: 0)
    client.blindAfterMove = [a, b, c]
    motion.apply(
      [a, b, c].map { WindowFrame($0, strip) }, current: client.frames, now: 0,
      client: client, report: &report, animated: true)
    motion.advance(now: 0.12, client: client, report: &report)
    #expect(report.count { $0 == .failed(.unresponsive) } == 3)
    let partial = try #require(client.frames[a])
    #expect(!Concealer.isReachable(partial, on: [laptop]))

    client.frames[b] = home
    client.frameTimeouts = []
    _ = motion.read([b], client: client, report: &report)
    motion.forget(c)
    // No more reads can succeed. Only A still needs a restore.
    client.unreadable = [a, b, c]
    let kept = try Stop.quit.restore(&session, motion: &motion, desktop: desktop)
    #expect(kept == [a])
  }

  @Test func refusedAndUnverifiedStripsStayNamedAndRecordedUntilRetry() throws {
    var session = shownSession()
    let strip = home.offsetBy(dx: -899, dy: 0)
    let client = ScriptedClient([a: strip, b: home, c: strip])
    let desktop = ScriptedDesktop(client, screens: [laptop])
    var motion = FrameApplier()
    var report = FrameReport()
    motion.apply(
      [WindowFrame(a, strip)], current: client.frames, now: 0, client: client, report: &report)
    // A was omitted from a later pass. C was revealed directly at its committed strip.
    session.placedFrames[session.model.focusedSpace] = [WindowFrame(c, strip)]
    client.ignoresMoves = [a]
    client.blindAfterMove = [c]
    #expect(
      session.prepareForRestore(
        motion: &motion, dragging: nil, desktop: desktop, motionIsCurrent: { true },
        invalidate: {}))
    var recovery = Recovery()
    func restore() -> [WindowID] {
      recovery.revealForPause(
        live: { _ in true }, concealer: &session.concealer, appHidden: { _ in false },
        screens: [laptop], client: client)
    }
    #expect(restore() == [a, c])
    #expect(session.save(to: desktop))
    #expect(try desktop.store.load().hidden.map(\.window.id) == [a, c])
    client.ignoresMoves = []
    client.frameTimeouts = []
    client.frames[c] = home
    #expect(restore().isEmpty)
    #expect(client.frames[c] == home)
    let restored = try #require(client.frames[a])
    #expect(Concealer.isReachable(restored, on: [laptop]))
    #expect(session.save(to: desktop))
    #expect(try desktop.store.load().hidden.isEmpty)
  }

  @Test func quittingAfterPauseRestoresHiddenAppParksButNeverUnminimizes() throws {
    let client = Client([a: home, b: home])
    var concealer = parked([a], client: client)
    client.minimized = [b]
    client.touched = []
    let legacy = RecoveryRecord(window: key(b), restore: home, minimized: true)
    var recovery = Recovery(saved([legacy]))
    #expect(pause(&recovery, &concealer, client: client, hiddenApps: [20]) == [a, b])
    #expect(client.touched.isEmpty)
    let quit = QuitRestoration(access: true, observing: false, paused: true)
    try #require(quit == .paused)
    let kept = recovery.revealForPause(
      live: { _ in true }, concealer: &concealer, appHidden: { _ in true },
      screens: [laptop], client: client, leaving: true)
    #expect(kept == [b])
    #expect(client.frames[a] == home && client.touched == [a])
    #expect(client.minimized == [b])
    #expect(recovery.leftover.hidden == [legacy])
  }

  @Test func revealsBallastHidesAndReturnsNothing() {
    let client = Client([a: home, b: home])
    var concealer = parked([a, b], client: client)
    var recovery = Recovery()
    #expect(pause(&recovery, &concealer, client: client).isEmpty)
    #expect(client.frames[a] == home && client.frames[b] == home)
    #expect(concealer.concealed.isEmpty)
  }

  @Test func userHiddenAppAndUserMinimizedWindowsAreNotTouched() {
    let client = Client([a: home, b: home, c: home])
    var concealer = parked([a, b, c], client: client)
    client.minimized.insert(c)
    let parkedA = client.frames[a]
    client.touched = []
    var recovery = Recovery()
    let left = pause(&recovery, &concealer, client: client, hiddenApps: [20])
    #expect(left == [a, b, c])
    #expect(client.frames[a] == parkedA)
    #expect(client.touched.isEmpty)
    client.minimized = []
    #expect(pause(&recovery, &concealer, client: client, hiddenApps: [20]) == [a, b])
    #expect(client.touched == [c])
    #expect(concealer.concealed[a] != nil && concealer.concealed[b] != nil)
  }

  @Test func legacyMinimizeComesBackOnlyWhenItsAppIsVisible() {
    let client = Client([a: home])
    client.minimized.insert(a)
    let record = RecoveryRecord(window: key(a), restore: home, minimized: true)
    let state = saved([record])
    var recovery = Recovery(state)
    var concealer = Concealer()
    #expect(pause(&recovery, &concealer, client: client, hiddenApps: [20]) == [a])
    #expect(client.minimized == [a] && client.touched.isEmpty)
    #expect(pause(&recovery, &concealer, client: client).isEmpty)
    #expect(client.minimized.isEmpty)
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func readErrorsFailClosedAndRetrySucceeds() {
    let client = Client([a: home, b: home])
    var concealer = parked([a, b], client: client)
    client.failing = [a]
    client.touched = []
    var recovery = Recovery()
    #expect(pause(&recovery, &concealer, client: client) == [a])
    #expect(client.touched == [b])
    client.failing = []
    #expect(pause(&recovery, &concealer, client: client).isEmpty)
    #expect(client.frames[a] == home)
  }

  @Test func carriedAndUnmatchedRecordsStayUnresolved() {
    let client = Client([a: CGRect(x: 1600, y: 0, width: 800, height: 600)])
    let carried = RecoveryRecord(window: key(a), restore: home, parked: client.frames[a])
    let gone = RecoveryRecord(window: key(c), restore: home)
    var recovery = Recovery(saved([carried, gone]))
    var concealer = Concealer()
    let liveA = recovery.revealForPause(
      live: { $0 == key(a) }, concealer: &concealer, appHidden: { _ in false },
      screens: [laptop], client: client)
    #expect(liveA == [c])
    #expect(client.frames[a] == home)
    #expect(recovery.leftover.hidden == [gone])
  }

  @Test func recordedUnreadableWindowStaysForNextAttempt() {
    let client = Client([a: home])
    client.failing = [a]
    let record = RecoveryRecord(window: key(a), restore: home)
    var recovery = Recovery(saved([record]))
    var concealer = Concealer()
    #expect(pause(&recovery, &concealer, client: client) == [a])
    #expect(recovery.leftover.hidden == [record])
    client.failing = []
    client.frames[a] = CGRect(x: 1600, y: 0, width: 800, height: 600)
    #expect(pause(&recovery, &concealer, client: client).isEmpty)
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func windowComesBackOntoTheCurrentDisplays() {
    let client = Client([a: home])
    var concealer = parked([a], client: client)
    let moved = area(5000, 1000, 800)  // the old display is gone
    var recovery = Recovery()
    #expect(pause(&recovery, &concealer, client: client, screens: [moved]).isEmpty)
    #expect(Concealer.isReachable(client.frames[a]!, on: [moved]))
  }
}
