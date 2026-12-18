import BallastCore
import CoreGraphics
import Testing

private let editor = WindowID(pid: 20, number: 201)
private let terminal = WindowID(pid: 30, number: 301)
private let browser = WindowID(pid: 40, number: 401)

/// A window server stand-in: apps may enforce a minimum size, refuse to answer, or answer late.
private final class FakeClient: FrameClient {
  var frames: [WindowID: CGRect]
  var minimums: [WindowID: CGSize] = [:]
  var shrinkStep: CGFloat?
  var unresponsive: Set<Int32> = []
  var calls = 0
  var writes = 0

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    calls += 1
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    guard let frame = frames[window] else { return .failure(.rejected) }
    return .success(frame)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    calls += 1
    writes += 1
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    var minimum = minimums[window] ?? .zero
    if let shrinkStep { minimum.width = max(minimum.width, current.width - shrinkStep) }
    frames[window] = CGRect(
      origin: target.origin,
      size: CGSize(
        width: max(target.width, minimum.width), height: max(target.height, minimum.height)))
    return .success(())
  }
}

/// Accessibility for whole apps, as one owner sees it: every request is counted per owner,
/// and a stalled owner times out on each one.
private final class CountingAX: ConcealClient {
  var frames: [WindowID: CGRect]
  var stalled: Set<Int32> = []
  var focused: [Int32: WindowID] = [:]
  private(set) var requests: [Int32: Int] = [:]

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  private func answer<T>(_ pid: Int32, _ reply: () -> Result<T, FrameError>) -> Result<
    T, FrameError
  > {
    requests[pid, default: 0] += 1
    return stalled.contains(pid) ? .failure(.unresponsive) : reply()
  }

  /// The owner's window list, as discovery asks for it.
  func windows(of pid: Int32) -> Result<[WindowID], FrameError> {
    answer(pid) { .success(frames.keys.filter { $0.pid == pid }.sorted { $0.number < $1.number }) }
  }

  func focusedWindow(of pid: Int32) -> Result<WindowID?, FrameError> {
    answer(pid) { .success(focused[pid]) }
  }

  func raise(_ window: WindowID) -> Result<Void, FrameError> { answer(window.pid) { .success(()) } }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    answer(window.pid) { frames[window].map { .success($0) } ?? .failure(.rejected) }
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    answer(window.pid) {
      frames[window] = target
      return .success(())
    }
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    answer(window.pid) { .success(false) }
  }
}

/// One Stack pass per screen, as the app runs it.
private func pass(
  _ applier: inout FrameApplier, _ client: some FrameClient, screens: [ScreenArea],
  windows: [WindowID], now: Double = 0
) -> FrameReport {
  var report = FrameReport()
  let current = applier.read(windows, client: client, report: &report)
  for (index, screen) in screens.enumerated() {
    let members = windows.filter {
      current[$0].flatMap { ScreenArea.index(of: $0, in: screens) } == index
    }
    let arrangement = StackLayout.arrange(
      LayoutInput(bounds: screen.visible, windows: members, minimums: applier.learnedMinimums))
    applier.apply(
      arrangement.tiles, current: current, now: now, client: client, report: &report)
  }
  return report
}

@Suite struct ScreenAreaTests {
  // A 2560x1440 external left of a 1512x982 Retina laptop (primary), a 1920x1080 monitor
  // stacked above the laptop, all in Cocoa coordinates (y up from the primary's bottom-left).
  static let laptop = ScreenArea(
    id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visible: CGRect(x: 0, y: 70, width: 1512, height: 879), primaryHeight: 982)
  static let left = ScreenArea(
    id: 2, frame: CGRect(x: -2560, y: -200, width: 2560, height: 1440),
    visible: CGRect(x: -2560, y: -200, width: 2560, height: 1415), primaryHeight: 982)
  static let above = ScreenArea(
    id: 3, frame: CGRect(x: 0, y: 982, width: 1920, height: 1080),
    visible: CGRect(x: 0, y: 982, width: 1920, height: 1055), primaryHeight: 982)

  @Test func convertsCocoaToAccessibilityCoordinates() {
    // Primary: menu bar (33 pt) at the top, Dock (70 pt) at the bottom.
    #expect(Self.laptop.frame == CGRect(x: 0, y: 0, width: 1512, height: 982))
    #expect(Self.laptop.visible == CGRect(x: 0, y: 33, width: 1512, height: 879))
    // Left display hangs 200 pt below the primary: negative x, top at 982 - 1240 = -258.
    #expect(Self.left.frame == CGRect(x: -2560, y: -258, width: 2560, height: 1440))
    #expect(Self.left.visible == CGRect(x: -2560, y: -233, width: 2560, height: 1415))
    // Stacked above: entirely negative y.
    #expect(Self.above.frame == CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    #expect(Self.above.visible == CGRect(x: 0, y: -1055, width: 1920, height: 1055))
  }

  @Test func windowsBelongToTheScreenTheyOverlapMost() {
    let screens = [Self.laptop, Self.left, Self.above]
    #expect(
      ScreenArea.index(of: CGRect(x: -400, y: 100, width: 600, height: 400), in: screens) == 1)
    #expect(
      ScreenArea.index(of: CGRect(x: 100, y: -500, width: 600, height: 400), in: screens) == 2)
    #expect(ScreenArea.index(of: CGRect(x: 100, y: 100, width: 600, height: 400), in: screens) == 0)
    // Fully off every screen: the nearest one (just right of the laptop's bottom-right).
    #expect(
      ScreenArea.index(of: CGRect(x: 1600, y: 800, width: 100, height: 100), in: screens) == 0)
    #expect(ScreenArea.index(of: .zero, in: []) == nil)
  }
}

@Suite struct FrameApplierTests {
  let screens = [ScreenAreaTests.laptop, ScreenAreaTests.left, ScreenAreaTests.above]

  @Test func tilesMoveAndResizeTogetherAndRetargetFromTheVerifiedFrame() throws {
    let start = CGRect(x: 40, y: 80, width: 600, height: 400)
    let goal = CGRect(x: 400, y: 20, width: 800, height: 700)
    let client = FakeClient([editor: start, terminal: goal])
    var applier = FrameApplier()
    var report = FrameReport()
    applier.apply(
      [WindowFrame(editor, goal), WindowFrame(terminal, start)], current: client.frames,
      now: 0, client: client, report: &report, animated: true)
    #expect(client.writes == 0)
    applier.advance(now: 0.04, client: client, report: &report)
    let middle = try #require(client.frames[editor])
    #expect(middle.minX > start.minX && middle.minX < goal.minX)
    #expect(middle.minY < start.minY && middle.minY > goal.minY)
    #expect(middle.width > start.width && middle.width < goal.width)
    #expect(middle.height > start.height && middle.height < goal.height)
    #expect(applier.note(editor, frame: middle) == .own)
    #expect(applier.destination(editor) == goal)
    #expect(applier.isMotionEcho(pid: editor.pid, buttonDown: false) { $0 == editor })
    #expect(!applier.isMotionEcho(pid: editor.pid, buttonDown: true) { $0 == editor })
    #expect(!applier.isMotionEcho(pid: editor.pid, buttonDown: false) { $0 == terminal })
    applier.apply(
      [WindowFrame(editor, start)], current: client.frames, now: 0.04,
      client: client, report: &report, animated: true)
    applier.advance(now: 0.05, client: client, report: &report)
    let reversed = try #require(client.frames[editor])
    #expect(reversed.minX < middle.minX && reversed.minX > start.minX)
    let writes = client.writes
    applier.advance(now: 0.21, client: client, report: &report)
    #expect(client.writes == writes + 2)
    #expect(client.frames == [editor: start, terminal: start])
    #expect(!applier.isAnimating)
    #expect(!applier.isMotionEcho(pid: editor.pid, buttonDown: false) { $0 == editor })
  }

  @Test func interruptionLeavesHandDragsAndHiddenWindowsAlone() {
    let start = CGRect(x: 200, y: 100, width: 600, height: 400)
    let client = FakeClient([editor: start, terminal: start, browser: start])
    var applier = FrameApplier()
    var report = FrameReport()
    applier.apply(
      [editor, terminal, browser].map { WindowFrame($0, ScreenAreaTests.laptop.visible) },
      current: client.frames, now: 0, client: client, report: &report, animated: true)
    applier.advance(now: 0.02, client: client, report: &report)
    let moved = start.offsetBy(dx: 75, dy: 0)
    client.frames[editor] = moved
    #expect(applier.note(editor, frame: moved) == .user)
    applier.forget(browser)
    let writes = client.writes
    applier.advance(now: 0.3, client: client, report: &report) { $0 != terminal }
    #expect(client.writes == writes)
    #expect(client.frames[editor] == moved)
    #expect(!applier.isAnimating)
  }

  @Test(arguments: [0.04, 1.0])
  func repeatedWriteRefusalGetsOneCorrection(tick: Double) throws {
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let window = try #require(session.model.space(fixture.one)?.windows.first)
    let client = desktop.client
    client.writes[window] = 0
    var applier = FrameApplier()
    func start(retrying: Set<WindowID>) {
      var pass = FrameReport()
      pass.retrying = retrying
      applier.apply(
        [WindowFrame(window, desktop.screens[0].visible)], current: client.frames,
        now: 0, client: client, report: &pass, animated: true)
    }
    func attempt(retrying: Set<WindowID>) throws -> Bool {
      start(retrying: retrying)
      var report = FrameReport()
      applier.advance(now: tick, client: client, report: &report)
      try #require(report.outcomes[window] == .failed(.rejected))
      return session.scheduleReflow(after: &report)
    }
    #expect(try attempt(retrying: []))
    let retrying = session.reflows.retrying
    #expect(session.reflows.take(settling: false) == [fixture.one])
    #expect(try !attempt(retrying: retrying))
    #expect(session.reflows.pending.isEmpty)
    // A new layout can reuse an in-flight correction's target without inheriting its budget.
    start(retrying: retrying)
    try #require(applier.isAnimating)
    #expect(try attempt(retrying: []))
  }

  @Test func cooldownDoesNotReviveDraggedConcealedOrHiddenMotions() throws {
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let shown = try #require(session.model.space(fixture.one))
    let dragged = shown.windows[0]
    let concealed = shown.windows[1]
    let hidden = WindowID(pid: dragged.pid, number: 90)
    session.model.adopt(hidden, into: fixture.two)
    desktop.client.frames[hidden] = desktop.client.frames[dragged]
    let windows = [dragged, concealed, hidden]
    var now = 0.0
    let client = GatedClient(desktop.client, gate: OwnerGate(clock: { now }))
    var applier = FrameApplier()
    var report = FrameReport()
    applier.apply(
      windows.map { WindowFrame($0, desktop.screens[0].visible) },
      current: desktop.client.frames, now: now, client: client, report: &report, animated: true)
    _ = try session.concealer.conceal(concealed, screens: desktop.screens, client: client).get()
    desktop.client.frameTimeouts = [dragged]
    #expect(client.frame(of: dragged) == .failure(.unresponsive))
    report = FrameReport()
    applier.advance(now: 1, client: client, report: &report, dragging: dragged) { _ in false }
    #expect(!applier.isAnimating && report.writes == 0)
    let scheduled = session.scheduleReflow(after: &report)
    now += OwnerGate.cooldown
    let recovered = session.reflows.recover(
      from: .complete, listed: windows, shown: [fixture.one, fixture.two], settling: false)
    #expect(!scheduled && !recovered && session.reflows.pending.isEmpty)
  }

  @Test func reduceMotionSettlesExistingMovesAndSkipsNewOnes() {
    let start = CGRect(x: 200, y: 100, width: 600, height: 400)
    let goal = ScreenAreaTests.laptop.visible
    let client = FakeClient([editor: start])
    var applier = FrameApplier()
    var report = FrameReport()
    applier.apply(
      [WindowFrame(editor, goal)], current: client.frames, now: 0, client: client, report: &report,
      animated: true)
    applier.advance(now: 0.01, client: client, report: &report, finish: true)
    #expect(client.frames[editor] == goal && !applier.isAnimating)
    applier.apply(
      [WindowFrame(editor, start)], current: client.frames, now: 0.02, client: client,
      report: &report, animated: false)
    #expect(client.frames[editor] == start && client.writes == 2)
  }

  @Test func animatedClampsAndTimeoutsSettleWithoutRepeatedWrites() {
    let start = CGRect(x: 0, y: 0, width: 1000, height: 700)
    let goal = CGRect(x: 20, y: 0, width: 300, height: 700)
    let client = FakeClient([editor: start, terminal: start])
    client.minimums[editor] = CGSize(width: 900, height: 0)
    client.unresponsive = [terminal.pid]
    let gated = GatedClient(client, gate: OwnerGate(clock: { 0 }))
    var applier = FrameApplier()
    var report = FrameReport()
    let tiles = [editor, terminal].map { WindowFrame($0, goal) }
    applier.apply(
      tiles, current: client.frames, now: 0, client: gated, report: &report, animated: true)
    applier.advance(now: 0.08, client: gated, report: &report)
    #expect(!applier.isAnimating)
    #expect(applier.learnedMinimums[editor]?.width == 900)
    #expect(report.outcomes[terminal] == .failed(.unresponsive))
    let calls = client.calls
    applier.apply(
      tiles, current: client.frames, now: 1, client: gated, report: &report, animated: true)
    #expect(!applier.isAnimating && client.calls == calls)
  }

  @Test func aStackReturningFromFullWidthDoesNotLearnTransientMinimums() throws {
    let bounds = CGRect(x: 0, y: 0, width: 1200, height: 700)
    let client = FakeClient([editor: bounds, terminal: bounds])
    client.shrinkStep = 110
    var applier = FrameApplier()
    func tiles() -> [WindowFrame] {
      StackLayout.arrange(
        LayoutInput(bounds: bounds, windows: [editor, terminal], minimums: applier.learnedMinimums)
      ).tiles
    }
    var report = FrameReport()
    let initial = tiles()
    applier.apply(initial, current: client.frames, now: 0, client: client, report: &report)
    #expect(applier.learnedMinimums.isEmpty)
    #expect(report.interrupted == [editor, terminal])
    var correction = FrameReport()
    correction.retrying = report.interrupted
    let targets = tiles()
    applier.apply(targets, current: client.frames, now: 1, client: client, report: &correction)
    #expect(correction.interrupted.isEmpty)
    let left = try #require(client.frames[editor])
    let right = try #require(client.frames[terminal])
    #expect(!left.intersects(right))
  }

  @Test func tilesAcrossNegativeAndStackedDisplaysThenWritesNothing() {
    let client = FakeClient([
      editor: CGRect(x: 100, y: 100, width: 500, height: 400),
      terminal: CGRect(x: -900, y: 0, width: 500, height: 400),
      browser: CGRect(x: 200, y: -700, width: 800, height: 600),
    ])
    var applier = FrameApplier()
    let first = pass(&applier, client, screens: screens, windows: [editor, terminal, browser])
    #expect(first.count { $0 == .moved } == 3)
    #expect(client.frames[editor] == ScreenAreaTests.laptop.visible)
    #expect(client.frames[terminal] == ScreenAreaTests.left.visible)
    #expect(client.frames[browser] == ScreenAreaTests.above.visible)

    let writes = client.writes
    let second = pass(&applier, client, screens: screens, windows: [editor, terminal, browser])
    #expect(second.writes == 0)
    #expect(client.writes == writes)
    #expect(second.count { $0 == .unchanged } == 3)
  }

  @Test(arguments: [
    CGRect(x: 100.5, y: 100.5, width: 800, height: 500),
    CGRect(x: 100, y: 100, width: 800.75, height: 500.25),
  ])
  func fractionalFloatingFramesStayUnchanged(frame: CGRect) {
    let client = FakeClient([editor: frame])
    var applier = FrameApplier()
    for _ in 0..<2 {
      let input = LayoutInput(
        bounds: ScreenAreaTests.laptop.visible, windows: [editor], frames: client.frames)
      var report = FrameReport()
      applier.apply(
        FloatingLayout.arrange(input).floats, current: client.frames, now: 0, client: client,
        report: &report)
      #expect(client.frames[editor] == frame)
      #expect(report.writes == 0)
    }
  }

  @Test func changingTheGapByOnePointMovesTheTileOnce() {
    let frame = CGRect(x: 20, y: 40, width: 600, height: 400)
    let client = FakeClient([editor: frame])
    let goal = frame.offsetBy(dx: 1, dy: 0)
    var applier = FrameApplier()
    var report = FrameReport()
    for _ in 0..<2 {
      applier.apply(
        [WindowFrame(editor, goal)], current: client.frames, now: 0, client: client,
        report: &report)
    }
    #expect(client.frames[editor] == goal)
    #expect(report.writes == 1)
  }

  @Test(arguments: [false, true])
  func newMinimumSchedulesOnlyTheAffectedStackOnce(animated: Bool) throws {
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let space = try #require(session.model.space(fixture.one))
    let screen = ScreenAreaTests.laptop
    let primary = space.windows[0]
    let column = space.windows[1]
    let client = FakeClient(desktop.client.frames)
    client.minimums[column] = CGSize(width: 900, height: 0)
    var applier = FrameApplier()

    func arrange(animated: Bool) throws -> FrameReport {
      let input = LayoutInput(
        bounds: screen.visible, gap: 8, outerGap: 8, windows: space.windows,
        minimums: applier.learnedMinimums, frames: client.frames)
      let key = LayoutKey(space: space.id, role: .builtIn)
      let pass = LayoutPass(
        space: space, screen: screen.id, role: .builtIn, layout: .stack,
        state: session.layoutStates[key] ?? .init(), input: input, motion: applier)
      var report = FrameReport()
      _ = try session.place(pass, desktop: desktop) { _ in
        _ = applier.apply(
          pass, current: client.frames, now: 0, client: client, report: &report, animated: animated)
      }.get()
      return report
    }

    var report = try arrange(animated: animated)
    if animated {
      let premature = session.scheduleReflow(after: &report)
      #expect(!premature)
      report = FrameReport()
      applier.advance(now: 1, client: client, report: &report)
    }
    #expect(applier.learnedMinimums[column]?.width == 900)
    let scheduled = session.scheduleReflow(after: &report)
    #expect(scheduled)
    #expect(session.reflows.take(settling: false) == [fixture.one])
    let duplicate = session.scheduleReflow(after: &report)
    #expect(!duplicate)
    var correction = try arrange(animated: false)
    let repeated = session.scheduleReflow(after: &correction)
    #expect(!repeated)
    let left = try #require(client.frames[primary])
    let right = try #require(client.frames[column])
    #expect(left.maxX + 8 == right.minX && right.width == 900)
    #expect(right.maxX == screen.visible.maxX - 8)
    #expect(
      session.placedFrames[space.id] == [WindowFrame(primary, left), WindowFrame(column, right)])
    #expect(try arrange(animated: false).writes == 0)
    #expect(desktop.activated.isEmpty && session.model.focusTarget == primary)
  }

  @Test func minimumSizeAppConvergesWithoutALoop() {
    let client = FakeClient([
      editor: CGRect(x: 100, y: 100, width: 500, height: 400),
      terminal: CGRect(x: 200, y: 200, width: 500, height: 400),
    ])
    client.minimums[terminal] = CGSize(width: 900, height: 300)
    var applier = FrameApplier()
    var reports: [FrameReport] = []
    for _ in 0..<4 {
      reports.append(pass(&applier, client, screens: screens, windows: [editor, terminal]))
    }
    // First pass: the terminal clamps after the bounded retries and its size is learned.
    #expect(
      reports[0].outcomes[terminal] == .clamped(CGRect(x: 756, y: 33, width: 900, height: 879)))
    #expect(applier.learnedMinimums[terminal] == CGSize(width: 900, height: 0))
    #expect(reports[0].writes <= 1 + FrameApplier.maxAttempts)
    // Second pass reflows around the learned minimum; afterwards nothing is written.
    #expect(reports[1].count { $0 == .moved } == 2)
    #expect(client.frames[terminal] == CGRect(x: 612, y: 33, width: 900, height: 879))
    #expect(client.frames[editor] == CGRect(x: 0, y: 33, width: 612, height: 879))
    #expect(reports[2].writes == 0)
    #expect(reports[3].writes == 0)
  }

  @Test func handResizeRetriesTheUnconstrainedTile() {
    let start = CGRect(x: 100, y: 100, width: 500, height: 400)
    let client = FakeClient([editor: start, terminal: start])
    client.minimums[terminal] = CGSize(width: 900, height: 0)
    var applier = FrameApplier()
    let windows = [editor, terminal]
    _ = pass(&applier, client, screens: screens, windows: windows)
    #expect(applier.learnedMinimums[terminal]?.width == 900)
    client.minimums[terminal] = nil
    client.frames[terminal] = start
    #expect(applier.note(terminal, frame: start) == .user)
    let report = pass(&applier, client, screens: screens, windows: windows)
    #expect(report.writes == 1)
    #expect(client.frames[terminal] == CGRect(x: 756, y: 33, width: 756, height: 879))
    #expect(applier.learnedMinimums[terminal] == nil)
  }

  @Test func layoutResetRetriesSettledTileOnlyOnce() {
    let start = CGRect(x: 100, y: 100, width: 500, height: 400)
    let client = FakeClient([editor: start])
    client.minimums[editor] = CGSize(width: 2000, height: 0)
    var applier = FrameApplier()
    let screen = [ScreenAreaTests.laptop]
    _ = pass(&applier, client, screens: screen, windows: [editor])
    applier.resetMinimum(for: editor)
    #expect(applier.learnedMinimums[editor] == nil)
    let retry = pass(&applier, client, screens: screen, windows: [editor])
    #expect(retry.writes == 3)
    #expect(applier.learnedMinimums[editor]?.width == 2000)
    #expect(pass(&applier, client, screens: screen, windows: [editor]).writes == 0)
  }

  @Test func clampedTargetIsNotFoughtOnLaterPasses() {
    // The app can never reach the layout's frame (it is wider than the display).
    let client = FakeClient([editor: CGRect(x: 100, y: 100, width: 500, height: 400)])
    client.minimums[editor] = CGSize(width: 2000, height: 0)
    var applier = FrameApplier()
    let first = pass(&applier, client, screens: [ScreenAreaTests.laptop], windows: [editor])
    #expect(first.writes == FrameApplier.maxAttempts)
    for _ in 0..<3 {
      #expect(
        pass(&applier, client, screens: [ScreenAreaTests.laptop], windows: [editor]).writes == 0)
    }
  }

  /// Two windows of one hung app and a healthy app: discovery, focus, frames, raising and a
  /// Space switch together cost the hung app one timeout per cooldown, never a closure or a
  /// lost hide, and it is managed again once it answers.
  @Test func stalledOwnerCostsOneTimeoutPerCooldownAcrossAllWork() throws {
    let editor2 = WindowID(pid: 20, number: 202)
    let start = CGRect(x: 100, y: 100, width: 500, height: 400)
    let ax = CountingAX([
      editor: start, editor2: start.offsetBy(dx: 20, dy: 20),
      terminal: start.offsetBy(dx: 100, dy: 100),
    ])
    let laptop = [ScreenAreaTests.laptop]
    var now = 0.0
    var started: [Int32: Double] = [20: 1000, 30: 1000]
    let gate = OwnerGate(clock: { now }, started: { started[$0] })
    let client = GatedClient(ax, gate: gate)
    var tracker = WindowTracker()
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    var applier = FrameApplier()
    var concealer = Concealer()
    let alive: Set<WindowID> = [editor, editor2, terminal]
    func discover() {
      for pid: Int32 in [20, 30] {
        let listed = gate.complete(pid) { try? gate.ask(pid) { ax.windows(of: pid) }.get() }
        for id in tracker.reconcile(pid: pid, listed: listed, alive: alive).added {
          model.adopt(id, into: id == editor2 ? two : one)
        }
      }
    }
    func focus() -> WindowID? { try? gate.ask(20) { ax.focusedWindow(of: 20) }.get() }
    /// Also returns where the terminal was before the switch.
    func work() -> (FrameReport, SwitchReport, CGRect?) {
      discover()
      discover()  // a second notification from the other window
      _ = focus()
      _ = focus()
      let report = pass(&applier, client, screens: laptop, windows: [editor, terminal], now: now)
      _ = gate.ask(20) { ax.raise(editor) }
      let tiled = ax.frames[terminal]
      // Showing Two hides One's windows and brings editor2 back.
      let switched = concealer.switchSpaces(
        conceal: [terminal, editor], reveal: [editor2], screens: laptop, client: client)
      return (report, switched, tiled)
    }

    // Healthy: everything is discovered and editor2 is hidden on Two.
    discover()
    #expect(tracker.windows == alive)
    #expect(concealer.conceal(editor2, screens: laptop, client: client) == .success(true))
    let hiddenRecord = concealer.concealed[editor2]
    _ = pass(&applier, client, screens: laptop, windows: [editor, terminal], now: now)

    // The editor hangs.
    now = 10
    ax.stalled = [20]
    let before = ax.requests
    let (report, switched, tiled) = work()
    #expect(ax.requests[20, default: 0] - before[20, default: 0] == 1)
    #expect(report.outcomes[editor] == .failed(.unresponsive))
    #expect(report.outcomes[terminal] == .moved)
    // Its windows are neither closed nor unlisted, and stay in their Spaces.
    #expect(tracker.windows == alive && tracker.listed == alive)
    #expect(model.space(one)?.windows == [editor, terminal])
    #expect(model.space(two)?.windows == [editor2])
    // The switch needed the editor: it failed whole, the terminal is back where it was and
    // editor2's hide and restore frame are still recorded.
    #expect(switched.failure?.window == editor)
    #expect(switched.failure?.error == .frame(.unresponsive))
    #expect(switched.concealed.isEmpty && switched.revealed.isEmpty)
    #expect(ax.frames[terminal] == tiled)
    #expect(Array(concealer.concealed.keys) == [editor2])
    #expect(concealer.concealed[editor2] == hiddenRecord)
    let state = RecoveryState(
      model: model, shown: one, concealer: concealer,
      key: { WindowKey(pid: $0.pid, started: 1000, number: $0.number) })
    #expect(state.hidden.map(\.window.id) == [editor2])

    // Still cooling down: nothing reaches the editor, the terminal keeps working.
    now = 10 + OwnerGate.cooldown - 0.1
    let cooling = ax.requests
    let terminalBefore = ax.requests[30, default: 0]
    _ = work()
    #expect(ax.requests[20] == cooling[20])
    #expect(ax.requests[30, default: 0] > terminalBefore)

    // After the cooldown one request probes it; still hung, it waits another cooldown.
    now = 10 + OwnerGate.cooldown
    _ = work()
    #expect(ax.requests[20, default: 0] - cooling[20, default: 0] == 1)

    // It answers again: managed as before, without a new listing or adoption.
    ax.stalled = []
    ax.focused[20] = editor
    now += OwnerGate.cooldown
    let (recovered, shown, _) = work()
    #expect(focus() == editor)
    // The editor still holds its tile; the terminal makes room for it again.
    #expect(recovered.outcomes[editor] == .unchanged)
    #expect(recovered.outcomes[terminal] == .moved)
    #expect(shown.failure == nil && shown.revealed == [editor2])
    #expect(Set(shown.concealed) == [editor, terminal])
    #expect(tracker.windows == alive && model.space(two)?.windows == [editor2])

    // A hang, then the app is relaunched under the same pid: the new process is asked at once.
    ax.stalled = [20]
    _ = gate.ask(20) { ax.raise(editor) }
    #expect(!gate.isAvailable(20))
    ax.stalled = []
    started[20] = 2000
    #expect(gate.isAvailable(20))
    #expect(try gate.ask(20) { ax.windows(of: 20) }.get() == [editor, editor2])
  }

  @Test func distinguishesOwnWritesFromHandDrags() {
    let client = FakeClient([editor: CGRect(x: 100, y: 100, width: 500, height: 400)])
    var applier = FrameApplier()
    _ = pass(&applier, client, screens: [ScreenAreaTests.laptop], windows: [editor])
    let tiled = ScreenAreaTests.laptop.visible
    // Notifications caused by Ballast's own write report the frame it verified.
    #expect(applier.note(editor, frame: tiled) == .own)
    #expect(applier.note(editor, frame: tiled.offsetBy(dx: 0.5, dy: 0)) == .own)
    // The user drags it away.
    #expect(applier.note(editor, frame: CGRect(x: 300, y: 300, width: 500, height: 400)) == .user)
    #expect(applier.note(editor, frame: tiled) == .user)
  }
}
