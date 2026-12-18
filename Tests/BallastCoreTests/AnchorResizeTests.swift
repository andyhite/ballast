import CoreGraphics
import Testing

@testable import BallastCore

@Suite struct AnchorResizeTests {
  private struct Rig {
    let fixture = SpaceTransitionTests()
    var session: SpaceSession
    let desktop: ScriptedDesktop
    let first, second: WindowID
    var input: LayoutInput
    var layout: LayoutName
    var applier = FrameApplier()
    var animated = false

    init(_ layout: LayoutName) throws {
      self.layout = layout
      (session, desktop) = try fixture.start()
      let windows = try #require(session.model.space(fixture.one)?.windows)
      first = windows[0]
      second = windows[1]
      input = LayoutInput(
        bounds: CGRect(x: -60, y: -60, width: 1080, height: 880),
        reserved: EdgeInsets(top: 40, left: 40), gap: 10, outerGap: 20, windows: windows)
      session.anchors[first] = .init(width: 0.4, height: 0.25)
    }

    mutating func groupFirstWithWiderSibling() -> WindowID {
      let sibling = WindowID(pid: first.pid, number: 3)
      session.model.adopt(sibling, into: fixture.one)
      desktop.client.frames[sibling] = desktop.client.frames[first]
      session.model.group(first, with: sibling)
      session.model.focus(first)
      session.anchors[sibling] = .init(width: 0.6, height: nil)
      return sibling
    }

    mutating func prepare(_ step: ActionStep = .none) throws -> LayoutPass {
      let space = try #require(session.model.space(fixture.one))
      let key = LayoutKey(space: space.id, role: .builtIn)
      input.windows = space.windows
      input.floating = space.floating
      input.frames = desktop.client.frames
      for window in space.windows {
        if let record = session.concealer.concealed[window] {
          input.frames[window] = record.restore
        }
      }
      input.anchors = session.anchors
      return LayoutPass(
        space: space, screen: 1, role: .builtIn, layout: layout,
        state: session.layoutStates[key] ?? .init(),
        input: input, motion: applier
      ) { state, input in
        if case .resize(let window, let axis, let delta, let edge) = step {
          state.resize(window, axis: axis, by: delta, edge: edge, in: &input)
        }
      }
    }

    mutating func place(_ pass: LayoutPass, retrying: Set<WindowID> = []) throws {
      var report = FrameReport()
      report.retrying = retrying
      let desktop = desktop
      let animated = animated
      let current = desktop.client.frames
      var applier = applier
      defer { self.applier = applier }
      var outcome: FrameOutcome?
      let result = session.place(
        pass, desktop: desktop,
        resizeOutcome: { outcome },
        apply: { _ in
          outcome = applier.apply(
            pass, current: current, now: 1, client: desktop.client,
            report: &report, animated: animated, screens: desktop.screens)
        })
      _ = try result.get()
      guard session.finishResizes(report, desktop: desktop) else {
        throw TransitionRefusal.notSaved(stranded: [])
      }
    }

    @discardableResult
    mutating func advance(at now: Double = 2, cancelling window: WindowID? = nil) throws
      -> FrameReport
    {
      var report = FrameReport()
      applier.advance(now: now, client: desktop.client, report: &report) { $0 != window }
      guard session.finishResizes(report, desktop: desktop) else {
        throw TransitionRefusal.notSaved(stranded: [])
      }
      return report
    }

    func savedAnchor() throws -> WindowAnchor? {
      try desktop.store.load().spaces.flatMap(\.anchors).first?.anchor
    }

    mutating func run(_ step: ActionStep = .none) throws {
      let pass = try prepare(step)
      try place(pass)
    }

    func frame(_ window: WindowID) throws -> CGRect {
      try #require(session.placedFrames[fixture.one]?.first { $0.window == window }?.frame)
    }
  }

  @Test(arguments: [LayoutName.stack, .scrolling, .track, .bsp])
  func dragAndRepeatedKeysUseTheSameIntendedWidth(_ layout: LayoutName) throws {
    var rig = try Rig(layout)
    let window = rig.first
    try rig.run()
    let start = try rig.frame(window)
    var end = start
    end.size.width += 50
    let drag = WindowDrag(
      window: window, start: start, end: end, pointer: CGPoint(x: end.maxX, y: end.midY))
    guard
      case .run(let actions) = drag.resolve(
        space: rig.fixture.one, frames: [], floats: [], floating: false, displays: [], spaceBar: [])
    else {
      Issue.record("The edge drag did not resize")
      return
    }
    let key = WindowAction.resize(.columns, by: WindowActions.resizeStep)
    rig.animated = true
    for (i, action) in (actions + [key, key]).enumerated() {
      rig.session.model.focus(window)
      let step = WindowActions.plan(action, model: &rig.session.model, context: .init(frames: []))
      rig.session.model.focus(rig.second)
      try rig.run(step)
      let width = CGFloat(450 + 50 * i)
      #expect(try rig.frame(window).width == width)
      #expect(rig.session.anchors == [window: .init(width: 0.4, height: 0.25)])
      #expect(rig.desktop.client.frames[window]?.width == start.width)
      #expect(rig.applier.destination(window)?.width == width)
    }
    try rig.advance(at: 1.04)
    #expect(rig.session.save(to: rig.desktop))
    #expect(try rig.savedAnchor() == WindowAnchor(width: 0.4, height: 0.25))
    try rig.advance()
    let saved = try rig.savedAnchor()
    #expect(saved == WindowAnchor(width: 0.55, height: 0.25))
    let final = try #require(rig.desktop.client.frames[window])
    #expect(rig.applier.note(window, frame: final) == .own)
    try rig.run()
    #expect(rig.session.anchors[window] == saved)
  }

  @Test(arguments: [true, false])
  func shutdownFinishesBeforeInvalidationUnlessDisplaysAlreadyChanged(current: Bool) throws {
    var rig = try Rig(.stack)
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    rig.animated = true
    try rig.run(.resize(rig.first, .columns, by: 50))
    try rig.advance(at: 1.04)
    let intermediate = rig.desktop.client.frames
    let first = try rig.frame(rig.first)
    let second = try rig.frame(rig.second)
    try #require(intermediate[rig.first] != first && intermediate[rig.second] != second)
    var valid = current
    #expect(
      rig.session.prepareForRestore(
        motion: &rig.applier, dragging: nil, desktop: rig.desktop,
        motionIsCurrent: { valid }, invalidate: { valid = false }))
    #expect(!valid && !rig.applier.isAnimating)
    if current {
      #expect(rig.desktop.client.frames[rig.first] == first)
      #expect(rig.desktop.client.frames[rig.second] == second)
      #expect(try rig.savedAnchor() == WindowAnchor(width: 0.45, height: 0.25))
    } else {
      #expect(rig.desktop.client.frames == intermediate)
      #expect(try rig.savedAnchor() == WindowAnchor(width: 0.4, height: 0.25))
    }
  }

  @Test(arguments: [false, true])
  func rejectedOrCancelledMotionDiscardsOnlyThePendingResize(cancel: Bool) throws {
    var rig = try Rig(.stack)
    let window = rig.first
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    rig.animated = true
    try rig.run(.resize(window, .columns, by: 50))
    #expect(rig.applier.destination(window)?.width == 450)
    if !cancel { rig.desktop.client.writes[window] = 0 }
    try rig.advance(cancelling: cancel ? window : nil)
    #expect(rig.desktop.client.frames[window]?.width == 400)
    #expect(rig.session.anchors[window]?.width == 0.4)
    #expect(try rig.savedAnchor()?.width == 0.4)
    rig.desktop.client.writes[window] = nil
    try rig.run(.resize(window, .columns, by: 25))
    try rig.advance()
    #expect(rig.desktop.client.frames[window]?.width == 425)
    #expect(try rig.savedAnchor()?.width == 0.425)
  }

  enum Interruption: CaseIterable {
    case refused, ignored, ignoredAfterTick, cancelled, retargeted, neighbourRefused, dragged
  }

  @Test(arguments: Interruption.allCases)
  func interruptedGrowRestoresTheNeighbourUnlessDragged(_ failure: Interruption) throws {
    var rig = try Rig(.stack)
    let (window, neighbour) = (rig.first, rig.second)
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    let before = rig.desktop.client.frames
    rig.animated = true
    try rig.run(.resize(window, .columns, by: 50))
    var cancelling: WindowID?
    var report = FrameReport()
    switch failure {
    case .refused: rig.desktop.client.writes[window] = 0
    case .ignored: rig.desktop.client.ignoresMoves.insert(window)
    case .ignoredAfterTick:
      try rig.advance(at: 1.04)
      let width = try #require(rig.desktop.client.frames[window]?.width)
      try #require(width > 400 && width < 450)
      rig.desktop.client.ignoresMoves.insert(window)
    case .cancelled: cancelling = window
    case .retargeted:
      try rig.advance(at: 1.04)
      let width = try #require(rig.desktop.client.frames[window]?.width)
      try #require(width > 400 && width < 450)
      rig.applier.cancelMotion(window, report: &report)
      #expect(rig.session.save(to: rig.desktop))
    case .neighbourRefused:
      rig.desktop.client.writes[neighbour] = 0
      var tick = try rig.advance(at: 1.04)
      let width = try #require(rig.desktop.client.frames[window]?.width)
      try #require(width > 400 && width < 450)
      rig.desktop.client.writes[neighbour] = nil
      let scheduled = rig.session.scheduleReflow(after: &tick)
      try #require(scheduled)
      let retrying = rig.session.reflows.retrying
      #expect(rig.session.reflows.take(settling: false) == [rig.fixture.one])
      let pass = try rig.prepare()
      try rig.place(pass, retrying: retrying)
      try #require(rig.applier.pendingResize(window) != nil)
      rig.desktop.client.writes[window] = 0
    case .dragged:
      var hand = try #require(before[window])
      hand.origin.x += 100
      rig.desktop.client.frames[window] = hand
      #expect(rig.applier.note(window, frame: hand) == .user)
    }
    #expect(rig.session.reflows.pending.isEmpty)
    if failure == .retargeted {
      try rig.advance()
    } else {
      report = try rig.advance(cancelling: cancelling)
    }
    #expect(rig.desktop.client.frames[neighbour] != before[neighbour])
    #expect(rig.session.anchors[window]?.width == 0.4)
    #expect(try rig.savedAnchor()?.width == 0.4)
    let scheduled = rig.session.scheduleReflow(after: &report)
    #expect(scheduled == (failure != .dragged))
    guard scheduled else {
      #expect(rig.session.reflows.pending.isEmpty && rig.desktop.activated.isEmpty)
      return
    }
    let retrying = rig.session.reflows.retrying
    let spaces = rig.session.reflows.take(settling: false)
    #expect(spaces == [rig.fixture.one])
    let duplicate = rig.session.scheduleReflow(after: &report)
    #expect(!duplicate)
    let correction = try rig.prepare()
    try rig.place(correction, retrying: retrying)
    var follow = try rig.advance()
    #expect(rig.desktop.client.frames[neighbour] == before[neighbour])
    #expect(try rig.frame(neighbour) == before[neighbour])
    let repeated = rig.session.scheduleReflow(after: &follow)
    #expect(!repeated)
    #expect(rig.session.reflows.pending.isEmpty && rig.desktop.activated.isEmpty)
    #expect(rig.session.anchors[window]?.width == 0.4)
    #expect(try rig.savedAnchor()?.width == 0.4)
  }

  enum NeighbourCorrection: CaseIterable { case beforeStall, duringCooldown, reportedAfterStall }

  @Test(arguments: NeighbourCorrection.allCases)
  func stalledGrowSurvivesNeighbourCorrection(_ timing: NeighbourCorrection) throws {
    var rig = try Rig(.stack)
    let (window, neighbour) = (rig.first, rig.second)
    let space = try #require(rig.session.model.space(rig.fixture.one))
    let base = rig.desktop.client
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    let before = base.frames
    rig.animated = true
    try rig.run(.resize(window, .columns, by: 50))
    try rig.advance(at: 1.02)
    base.writes[neighbour] = 0
    var rejection = try rig.advance(at: 1.04)
    base.writes[neighbour] = nil
    try #require(rejection.outcomes[neighbour] == .failed(.rejected))
    func takeCorrection() throws -> Set<WindowID> {
      let retrying = rig.session.reflows.retrying
      let requested = rig.session.reflows.take(settling: false)
      try #require(requested == [space.id])
      return retrying
    }
    if timing != .reportedAfterStall {
      let scheduled = rig.session.scheduleReflow(after: &rejection)
      try #require(scheduled)
    }
    if timing == .beforeStall {
      let retrying = try takeCorrection()
      let pass = try rig.prepare()
      try rig.place(pass, retrying: retrying)
      rig.session.reflows.finishReflow()
    }

    var now = 1.05
    let client = GatedClient(base, gate: OwnerGate(clock: { now }))
    base.onWrite = { if $0 == window { now += OwnerGate.slowAnswer + 0.1 } }
    var stall = FrameReport()
    rig.applier.advance(now: now, client: client, report: &stall)
    base.onWrite = { _ in }
    try #require(stall.outcomes[window] == .failed(.unresponsive))
    let early = rig.session.scheduleReflow(after: &stall)
    #expect(!early && !rig.applier.isAnimating)
    if timing == .reportedAfterStall {
      let scheduled = rig.session.scheduleReflow(after: &rejection)
      try #require(scheduled)
    }
    if timing != .beforeStall {
      var reads = FrameReport()
      reads.retrying = try takeCorrection()
      let frames = rig.applier.read(space.windows, client: client, report: &reads)
      try #require(frames.isEmpty)
      rig.session.reflows.arranged(space.id, [], unresponsive: reads.unresponsive(in: space))
      rig.session.reflows.finishReflow()
    }

    now += OwnerGate.cooldown
    let listed = try client.gate.ask(window.pid) { .success(space.windows) }.get()
    func recover() -> Bool {
      rig.session.reflows.recover(
        from: .complete, listed: listed, shown: [space.id], settling: false)
    }
    try #require(recover())
    let retrying = try takeCorrection()
    let correction = try rig.prepare()
    try rig.place(correction, retrying: retrying)
    rig.session.reflows.finishReflow()
    var follow = try rig.advance()
    let repeated = rig.session.scheduleReflow(after: &follow)
    #expect(!repeated && !recover() && rig.session.reflows.pending.isEmpty)
    #expect(base.frames == before && rig.desktop.activated.isEmpty)
    #expect(try rig.frame(neighbour) == before[neighbour])
    #expect(try rig.savedAnchor()?.width == 0.4)
    #expect(rig.session.anchors[window]?.width == 0.4)
  }

  @Test func changedLayoutOrNewerPreferenceSupersedesPendingMotion() throws {
    var rig = try Rig(.stack)
    let window = rig.first
    try rig.run()
    rig.animated = true
    try rig.run(.resize(window, .columns, by: 50))
    rig.layout = .scrolling
    try rig.run()
    try rig.advance()
    #expect(rig.session.anchors[window]?.width == 0.4)
    try rig.run(.resize(window, .columns, by: 50))
    rig.session.anchors[window] = .init(width: 0.6, height: nil)
    #expect(rig.session.save(to: rig.desktop))
    try rig.advance()
    #expect(rig.session.anchors[window]?.width == 0.6)
    #expect(try rig.savedAnchor()?.width == 0.6)
  }

  @Test func ignoredOrPartiallyWrittenMotionDoesNotTeachTheTarget() throws {
    var rig = try Rig(.stack)
    let window = rig.first
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    rig.animated = true
    try rig.run(.resize(window, .columns, by: 50))
    rig.desktop.client.ignoresMoves.insert(window)
    try rig.advance()
    #expect(try rig.savedAnchor()?.width == 0.4)
    #expect(throws: TransitionRefusal.notPrepared) {
      try rig.run(.resize(window, .columns, by: 50))
    }
    rig.animated = false
    #expect(throws: TransitionRefusal.notPrepared) {
      try rig.run(.resize(window, .columns, by: 60))
    }
    #expect(try rig.savedAnchor()?.width == 0.4)
    rig.animated = true
    rig.desktop.client.ignoresMoves.remove(window)
    try rig.run(.resize(window, .columns, by: 75))
    try rig.advance(at: 1.04)
    rig.desktop.client.writes[window] = 0
    try rig.advance()
    #expect(rig.session.anchors[window]?.width == 0.4)
    #expect(try rig.savedAnchor()?.width == 0.4)
  }

  @Test(arguments: [true, false])
  func sameGoalReflowKeepsTheAnimatedResizeAndLearnsTheFinalWidth(animatedReflow: Bool) throws {
    var rig = try Rig(.stack)
    let window = rig.first
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    rig.animated = true
    try rig.run(.resize(window, .columns, by: 50))
    try rig.advance(at: 1.11)
    #expect(rig.desktop.client.frames[window]?.width == 449)
    #expect(rig.session.anchors[window]?.width == 0.4)
    rig.animated = animatedReflow
    try rig.run()
    if animatedReflow {
      #expect(rig.session.anchors[window]?.width == 0.4)
      try rig.advance()
    }
    #expect(rig.desktop.client.frames[window]?.width == 450)
    #expect(rig.session.anchors[window]?.width == 0.45)
    #expect(try rig.savedAnchor()?.width == 0.45)
    try rig.run()
    #expect(rig.session.anchors[window]?.width == 0.45)
    #expect(try rig.frame(window).width == 450)
  }

  @Test(arguments: [false, true])
  func focusRetargetsThePendingScrollingResize(animatedReflow: Bool) throws {
    var rig = try Rig(.scrolling)
    let window = rig.first
    rig.input.preferences.scrollingWidth = 70
    try rig.run()
    rig.animated = true
    try rig.run(.resize(window, .columns, by: 50))
    let goal = try #require(rig.applier.destination(window))
    try rig.advance(at: 1.04)
    rig.session.model.focus(rig.second)
    rig.animated = animatedReflow
    try rig.run()
    let replacement = try rig.frame(window)
    #expect(replacement.minX != goal.minX && replacement.width == 450)
    if animatedReflow {
      #expect(rig.session.anchors[window]?.width == 0.4)
      try rig.advance()
    }
    #expect(rig.desktop.client.frames[window] == replacement)
    #expect(try rig.savedAnchor()?.width == 0.45)
    let status = try #require(rig.session.anchorOutcome(for: window)?.width)
    #expect(status.requested == 450 && status.constraint == nil)
    rig.session.model.focus(window)
    try rig.run()
    #expect(try rig.frame(window).width == 450)
  }

  @Test func maximizeDuringSettlingRefusesBeforePlacement() throws {
    var rig = try Rig(.stack)
    try rig.run()
    let before = rig.desktop.client.frames
    let recording = Recording()
    let trace = recording.trace().measure(.shortcut) { InteractionTrace.enqueue() }
    var unavailable = false
    InteractionTrace.execute(trace) {
      let changed = WindowActions.adjustFocused(
        settling: true, target: rig.session.model.focusTarget,
        unavailable: { unavailable = true },
        place: { window, _ in
          var state = SpaceLayoutState()
          state.toggleMaximize(window)
          return true
        },
        finish: { (_: [TransitionRefusal]) in Issue.record("Maximize attempted placement") })
      #expect(!changed)
    }
    #expect(unavailable && rig.desktop.client.frames == before)
    #expect(recording.outcomes == [.refused])
  }

  @Test(arguments: [GridLayout.Axis.columns, .rows])
  func anchoredResizeDistinguishesRefusalFromNoChange(_ axis: GridLayout.Axis) throws {
    var rig = try Rig(.stack)
    let window = rig.second
    rig.session.anchors = [window: .init(width: 0.59, height: nil)]
    rig.input.minimums[rig.first] = CGSize(width: 399, height: 0)
    try rig.run()
    rig.session.model.focus(window)
    try #require(rig.session.save(to: rig.desktop))
    let before = rig.desktop.client.frames
    rig.desktop.client.ignoresMoves.insert(window)
    let recording = Recording()
    let trace = recording.trace().measure(.shortcut) { InteractionTrace.enqueue() }
    var errors: [TransitionRefusal] = []
    InteractionTrace.execute(trace) {
      let changed = WindowActions.adjustFocused(
        settling: false, target: rig.session.model.focusTarget,
        unavailable: { Issue.record("Missing focused window") },
        place: { target, failures in
          do {
            try rig.run(.resize(target, axis, by: -50))
          } catch let refusal as TransitionRefusal {
            failures.append(refusal)
          } catch {
            Issue.record(error)
          }
          return rig.desktop.client.frames != before
        },
        finish: { errors = $0 })
      #expect(!changed)
    }
    #expect(rig.desktop.client.frames == before)
    #expect(errors == (axis == .columns ? [.notPrepared] : []))
    #expect(recording.outcomes == (axis == .columns ? [.refused] : [.completed]))
  }

  @Test(arguments: [false, true])
  func refusedResizeLeavesTheNeighbourInPlace(animated: Bool) throws {
    var rig = try Rig(.stack)
    let window = rig.second
    rig.session.anchors = [window: .init(width: 0.59, height: nil)]
    // A one-point step writes immediately even when animation is enabled.
    rig.input.minimums[rig.first] = CGSize(width: 399, height: 0)
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    let before = rig.desktop.client.frames
    rig.desktop.client.ignoresMoves.insert(window)
    rig.animated = animated
    let delta: CGFloat = animated ? 1 : -50
    #expect(throws: TransitionRefusal.notPrepared) {
      try rig.run(.resize(window, .columns, by: delta))
    }
    try rig.advance()
    #expect(rig.desktop.client.frames == before)
    #expect(try rig.frame(rig.first) == before[rig.first])
    #expect(try rig.savedAnchor()?.width == 0.59)
  }

  @Test(arguments: [CGFloat(50), 1, -50, -1])
  func refusedScrollingResizeRestoresOverflowAndRecovery(_ delta: CGFloat) throws {
    var rig = try Rig(.scrolling)
    let window = rig.first
    let neighbour = rig.second
    let width: CGFloat = delta < 0 ? 990 : (delta == 1 ? 989 : 980)
    rig.session.anchors[window] = .init(width: width / 1000, height: nil)
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    let recovery = try rig.desktop.store.load()
    let concealed = rig.session.concealer.concealed
    let frames = rig.desktop.client.frames
    let placed = rig.session.placedFrames
    #expect((concealed[neighbour] != nil) == (delta < 0))
    rig.animated = abs(delta) == 1
    rig.desktop.client.ignoresMoves.insert(window)
    let pass = try rig.prepare(.resize(window, .columns, by: delta))
    #expect(pass.overflow.contains(neighbour) == (delta > 0))
    #expect(throws: TransitionRefusal.notPrepared) { try rig.place(pass) }
    try rig.advance()
    #expect(rig.desktop.client.frames == frames)
    #expect(rig.session.concealer.concealed == concealed)
    #expect(rig.session.placedFrames == placed)
    #expect(try rig.desktop.store.load() == recovery)
  }

  @Test func refusedResizeRestoresAnInterruptedNeighbourWhereItWas() throws {
    var rig = try Rig(.scrolling)
    rig.session.anchors[rig.first] = .init(width: 0.98, height: nil)
    try rig.run()
    let client = rig.desktop.client
    let neighbour = rig.second
    rig.desktop.destinations[neighbour] = client.frames[neighbour]
    client.frames[neighbour]?.origin.x = 930
    client.ignoresMoves.insert(rig.first)
    #expect(throws: TransitionRefusal.notPrepared) {
      try rig.run(.resize(rig.first, .columns, by: 50))
    }
    #expect(client.frames[neighbour]?.minX == 930)
  }

  @Test func refusedResizeReportsANeighbourThatCannotBePutBack() throws {
    var rig = try Rig(.scrolling)
    rig.session.anchors[rig.first] = .init(width: 0.98, height: nil)
    try rig.run()
    let neighbour = rig.second
    let before = rig.desktop.client.frames[neighbour]
    rig.desktop.client.writes[neighbour] = 1
    rig.desktop.client.ignoresMoves.insert(rig.first)
    #expect(throws: TransitionRefusal.cancelled(stranded: [neighbour])) {
      try rig.run(.resize(rig.first, .columns, by: 50))
    }
    let key = rig.desktop.key(neighbour)
    let record = try rig.desktop.store.load().hidden.first { $0.window == key }
    #expect(record?.restore == before)
  }

  @Test(arguments: [false, true])
  func onePointResizeAtTheNeighborMinimumRequiresMovement(ignored: Bool) throws {
    var rig = try Rig(.stack)
    let window = rig.first
    rig.input.minimums[rig.second] = CGSize(width: 589, height: 100)
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    rig.animated = true
    let step = ActionStep.resize(window, .columns, by: 50)
    if ignored {
      rig.desktop.client.ignoresMoves.insert(window)
      for _ in 0..<2 {
        #expect(throws: TransitionRefusal.notPrepared) { try rig.run(step) }
      }
    } else {
      try rig.run(step)
    }
    let width: CGFloat = ignored ? 400 : 401
    #expect(rig.desktop.client.frames[window]?.width == width)
    #expect(rig.session.anchors[window]?.width == width / 1000)
    #expect(try rig.savedAnchor()?.width == width / 1000)
  }

  @Test func edgeDragAlreadyAtTheTargetStillSavesTheShare() throws {
    var rig = try Rig(.stack)
    let window = rig.first
    try rig.run()
    rig.desktop.client.frames[window]?.size.width = 450
    rig.animated = true
    try rig.run(.resize(window, .columns, by: 50, edge: .trailing))
    #expect(rig.session.anchors[window]?.width == 0.45)
    #expect(try rig.savedAnchor()?.width == 0.45)
  }

  @Test func failedSaveAfterMotionKeepsThePreviousShare() throws {
    var rig = try Rig(.stack)
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    rig.animated = true
    try rig.run(.resize(rig.first, .columns, by: 50))
    rig.desktop.failSaves = true
    #expect(throws: TransitionRefusal.notSaved(stranded: [])) { try rig.advance() }
    #expect(rig.session.anchors[rig.first]?.width == 0.4)
    #expect(try rig.savedAnchor()?.width == 0.4)
  }

  @Test func changingLayoutInvalidatesThePreparedResizeButNotTheNextKey() throws {
    var rig = try Rig(.stack)
    try rig.run()
    let key = ActionStep.resize(rig.first, .columns, by: 50)
    let stale = try rig.prepare(key)
    rig.layout = .scrolling
    try rig.run()
    #expect(throws: TransitionRefusal.self) { try rig.place(stale) }
    #expect(rig.session.anchors[rig.first]?.width == 0.4)
    try rig.run(key)
    #expect(rig.session.anchors[rig.first]?.width == 0.45)
    try rig.run(.resize(rig.second, .columns, by: 50))
    #expect(rig.session.anchors[rig.second] == nil)
    #expect(rig.session.anchors[rig.first]?.width == 0.45)
  }

  @Test func sharedDividerKeepsTheNeighborsPreferredSize() throws {
    var rig = try Rig(.stack)
    let neighbor = WindowAnchor(width: 0.59, height: 0.8)
    rig.session.anchors[rig.second] = neighbor
    try rig.run()
    try rig.run(.resize(rig.first, .columns, by: 80, edge: .trailing))
    #expect(rig.session.anchors[rig.first] == WindowAnchor(width: 0.48, height: 0.25))
    #expect(try rig.frame(rig.second).width == 550)
    #expect(rig.session.anchors[rig.second] == neighbor)
    try rig.run(.resize(rig.second, .columns, by: -20, edge: .leading))
    #expect(rig.session.anchors[rig.first]?.width == 0.48)
    #expect(rig.session.anchors[rig.second] == WindowAnchor(width: 0.53, height: 0.8))
  }

  @Test(arguments: [CGFloat(-50), 0, 50])
  func groupOnlyLearnsAKeyStepThatMovesItsDivider(_ delta: CGFloat) throws {
    var rig = try Rig(.stack)
    let member = rig.first
    let sibling = rig.groupFirstWithWiderSibling()
    let other = WindowAnchor(width: 0.6, height: nil)
    try rig.run()
    #expect(try rig.frame(member).width == 600)
    #expect(rig.session.save(to: rig.desktop))
    var writes = 0
    rig.desktop.client.beforeWrite = { _ in writes += 1 }
    let frames = try #require(rig.session.placedFrames[rig.fixture.one])
    let step = WindowActions.plan(
      .resize(.columns, by: delta), model: &rig.session.model, context: .init(frames: frames))
    try rig.run(step)

    let width: CGFloat = delta > 0 ? 650 : 600
    let active = WindowAnchor(width: delta > 0 ? 0.65 : 0.4, height: 0.25)
    if delta <= 0 { #expect(writes == 0) }
    #expect(try rig.frame(member).width == width)
    #expect(rig.desktop.client.frames[member]?.width == width)
    #expect(rig.session.anchors == [member: active, sibling: other])
    #expect(rig.session.anchorOutcome(for: member)?.width?.requested == (delta > 0 ? 650 : 400))
    let saved = try rig.desktop.store.load().spaces.flatMap(\.anchors)
    #expect(saved.first { $0.window == rig.desktop.key(member) }?.anchor == active)
    #expect(saved.first { $0.window == rig.desktop.key(sibling) }?.anchor == other)
  }

  @Test func maskedKeyKeepsThePendingGroupDestination() throws {
    var rig = try Rig(.stack)
    let member = rig.first
    let sibling = rig.groupFirstWithWiderSibling()
    rig.session.anchors[member] = .init(width: 0.7, height: nil)
    try rig.run()
    rig.animated = true
    try rig.run(.resize(member, .columns, by: -150))
    try rig.advance(at: 1.04)
    try rig.run(.resize(member, .columns, by: -25))
    #expect(rig.applier.destination(member)?.width == 600)
    #expect(rig.session.anchors[member]?.width == 0.7)
    try rig.advance()
    #expect(rig.desktop.client.frames[member]?.width == 600)
    #expect(rig.session.anchors[member]?.width == 0.55)
    #expect(rig.session.anchors[sibling]?.width == 0.6)
  }

  @Test func cancelledGrowIsNotTheBaselineForAMaskedShrink() throws {
    var rig = try Rig(.stack)
    let member = rig.first
    let sibling = rig.groupFirstWithWiderSibling()
    try rig.run()
    #expect(rig.session.save(to: rig.desktop))
    rig.animated = true
    try rig.run(.resize(member, .columns, by: 50))
    try rig.advance(cancelling: member)
    try rig.run(.resize(member, .columns, by: -50))
    try rig.advance()
    #expect(rig.desktop.client.frames[member]?.width == 600)
    #expect(rig.session.anchors[member]?.width == 0.4)
    #expect(rig.session.anchors[sibling]?.width == 0.6)
    let saved = try rig.desktop.store.load().spaces.flatMap(\.anchors)
    #expect(saved.first { $0.window == rig.desktop.key(member) }?.width == 0.4)
  }

  @Test(arguments: [LayoutName.track, .bsp])
  func heightUsesTheWholeUsableAreaAndOnlyTheSelectedMember(_ layout: LayoutName) throws {
    var rig = try Rig(layout)
    let member = WindowID(pid: rig.first.pid, number: 3)
    let sibling = rig.second
    let bottom = WindowID(pid: rig.first.pid, number: 4)
    for window in [member, bottom] {
      rig.session.model.adopt(window, into: rig.fixture.one)
      rig.desktop.client.frames[window] = rig.desktop.client.frames[sibling]
    }
    rig.session.model.group(member, with: sibling)
    rig.session.model.focus(member)
    rig.input.preferences.trackGroupSize = 3
    rig.input.minimums[bottom] = CGSize(width: 100, height: 290)
    rig.session.anchors[rig.first] = nil
    let other = WindowAnchor(width: 0.5, height: 0.4)
    rig.session.anchors[sibling] = other
    rig.session.anchors[member] = .init(width: 0.23, height: 0.45)
    if layout == .track { rig.session.model.setFloating(rig.first, true) }
    try rig.run()
    try rig.run(.resize(member, .rows, by: 200, edge: .trailing))
    #expect(try rig.frame(member).height == 500)
    #expect(rig.session.anchors[member] == WindowAnchor(width: 0.23, height: 0.625))
    #expect(rig.session.anchors[sibling] == other)
    try rig.run(.resize(member, .rows, by: -220, edge: .trailing))
    #expect(rig.session.anchors[member]?.height == 0.35)
    #expect(rig.session.anchorOutcome(for: member)?.height?.requested == 280)
    #expect(try rig.frame(member).height == 320)
    #expect(rig.session.anchors[sibling] == other)
    try rig.run(.resize(member, .rows, by: -20))
    #expect(rig.session.anchors[member]?.height == 0.35)
    #expect(rig.session.anchorOutcome(for: member)?.height?.requested == 280)
    rig.session.model.focus(sibling)
    try rig.run()
    #expect(try rig.frame(sibling).height == 320)
  }

  @Test func refusedCancelledAndUnsavedPassesDoNotTeachSizes() throws {
    var rig = try Rig(.stack)
    try rig.run()
    let original = rig.session.anchors
    let pass = try rig.prepare(.resize(rig.first, .columns, by: 75, edge: nil))
    #expect(rig.session.anchors == original)
    rig.desktop.displaysChange = true
    #expect(throws: TransitionRefusal.self) { try rig.place(pass) }
    rig.desktop.displaysChange = false
    rig.desktop.client.writes[rig.first] = 0
    #expect(throws: TransitionRefusal.self) { try rig.place(pass) }
    rig.desktop.client.writes[rig.first] = nil
    rig.desktop.failSaves = true
    #expect(throws: TransitionRefusal.self) { try rig.place(pass) }
    #expect(rig.session.anchors == original)
    #expect(try rig.frame(rig.first).width == 400)
  }

  @Test func smallerDisplayAndBlockedStepsRestoreTheManualShare() throws {
    var rig = try Rig(.stack)
    try rig.run(.resize(rig.first, .columns, by: 100, edge: nil))
    let saved = rig.session.anchors
    rig.input.bounds.size.width = 680
    rig.input.minimums[rig.second] = CGSize(width: 390, height: 200)
    try rig.run()
    #expect(try rig.frame(rig.first).width == 200)
    for amount: CGFloat in [0, 0.3, 50, .infinity] {
      try rig.run(.resize(rig.first, .columns, by: amount, edge: nil))
      #expect(rig.session.anchors == saved)
    }
    rig.input.bounds.size.width = 1080
    try rig.run()
    #expect(try rig.frame(rig.first).width == 500)
    #expect(rig.session.anchors == saved)
  }

  @Test func unsupportedAndSuspendedActionsLeaveRequestsAlone() throws {
    var rig = try Rig(.stack)
    let saved = rig.session.anchors
    for layout in [LayoutName.stack, .scrolling, .grid, .monocle, .floating] {
      rig.layout = layout
      try rig.run(.resize(rig.first, .rows, by: 50, edge: nil))
      #expect(rig.session.anchors == saved)
    }
    rig.layout = .stack
    let key = LayoutKey(space: rig.fixture.one, role: .builtIn)
    var state = SpaceLayoutState()
    state.toggleMaximize(rig.first)
    rig.session.layoutStates[key] = state
    try rig.run(.resize(rig.first, .columns, by: 50, edge: nil))
    #expect(rig.session.anchors == saved)
    rig.session.layoutStates[key] = .init()
    rig.session.model.setFloating(rig.first, true)
    try rig.run(.resize(rig.first, .columns, by: 50, edge: nil))
    #expect(rig.session.anchors == saved)
  }
}
