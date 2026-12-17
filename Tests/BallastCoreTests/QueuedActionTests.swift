import CoreGraphics
import Testing

@testable import BallastCore

@Suite struct QueuedActionTests {
  private let fixture = SpaceTransitionTests()
  private let left = WindowID(pid: 10, number: 1)
  private let right = WindowID(pid: 10, number: 2)

  private var tracker: WindowTracker {
    var tracker = WindowTracker()
    tracker.reconcile(pid: left.pid, listed: [left, right], alive: nil)
    return tracker
  }

  @Test(arguments: ["focus-right", "layout-bsp"])
  func widerUsesThePrecedingCommandWithoutWaitingForPublication(_ key: String) throws {
    var (session, desktop) = try fixture.start()
    let actions = try [key, "grow-width"].map { name in
      try #require(ShortcutAction.named(name)?.action)
    }
    let inputBounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
    var input = LayoutInput(bounds: inputBounds, windows: [left, right])
    var state = SpaceLayoutState()
    let tracker = tracker
    let old = try #require(
      ResizeTarget.resolve(in: session, pinned: nil, layout: state.layout, tracker: tracker))
    let frames = state.arrange(input, focus: left).tiles
    switch actions[0] {
    case .setFocusedLayout(let layout):
      let resolved = try #require(session.setup.current?.resolution.spaces[fixture.one])
      var working = WorkingLayouts()
      working.set(layout, for: fixture.one, resolved: resolved)
      state.select(working.layout(of: fixture.one, resolved: resolved))
    default:
      let (step, _) = session.beginAction(
        actions[0], context: .init(frames: frames), desktop: desktop)
      #expect(step == .focus(right))
    }

    // The old pin must stop a repeat, but must not veto a new press.
    #expect(
      ResizeTarget.resolve(in: session, pinned: old, layout: state.layout, tracker: tracker) == nil)
    let target = try #require(
      ResizeTarget.resolve(in: session, pinned: nil, layout: state.layout, tracker: tracker))
    let expected = key == "focus-right" ? right : left
    #expect(target.name.window == expected)
    #expect(target.layout == (key == "layout-bsp" ? .bsp : .stack))
    let context = ActionContext(frames: frames, layout: target.layout)
    let (step, _) = session.beginAction(actions[1], context: context, desktop: desktop)
    guard case .resize(let id, let axis, let delta, let edge) = step, id == target.name.window
    else {
      Issue.record("Wider did not reach the worker's focus")
      return
    }
    func width() throws -> CGFloat {
      let tiles = state.arrange(input, focus: expected).tiles
      return try #require(tiles.first { $0.window == expected }?.frame.width)
    }
    let before = try width()
    state.resize(id, axis: axis, by: delta, edge: edge, in: &input)
    #expect(try width() == before + WindowActions.resizeStep)
    if key == "layout-bsp" { #expect(state.primaryRatio == 0.5) }
  }

  enum Change: CaseIterable {
    case focus, layout, comparison, hiddenSpace, display, membership, floating, maximized
    case concealed, absent, lifetime
  }

  @Test(arguments: Change.allCases)
  func heldResizeStopsWhenItsTargetChanges(_ change: Change) throws {
    var (session, desktop) = try fixture.start()
    var tracker = tracker
    var layout = LayoutName.stack
    func resolve(_ pinned: ResizeTarget?) -> ResizeTarget? {
      ResizeTarget.resolve(in: session, pinned: pinned, layout: layout, tracker: tracker)
    }
    let target = try #require(resolve(nil))
    #expect(resolve(target) != nil)
    switch change {
    case .focus: session.model.focus(right)
    case .layout: layout = .bsp
    case .comparison: try session.startComparison(focused: left, desktop: desktop)
    case .hiddenSpace: session.setup.show(fixture.two)
    case .display:
      let replacement = DisplayDescriptor(
        id: 9, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800))
      session.setup.displaysChanged([replacement], model: session.model, saved: [:])
      try #require(session.isShown(fixture.one))
    case .membership:
      session.model.move(left, to: fixture.two)
      session.setup.show(fixture.two)
      session.model.focus(left)
    case .floating: session.model.setFloating(left, true)
    case .maximized:
      let key = LayoutKey(space: fixture.one, role: .builtIn)
      session.layoutStates[key, default: .init()].toggleMaximize(left)
    case .concealed:
      _ = try session.concealer.conceal(left, screens: desktop.screens, client: desktop.client)
        .get()
    case .absent:
      tracker.reconcile(pid: left.pid, listed: [right], alive: [left, right])
      #expect(tracker.name(of: left) == target.name)
    case .lifetime:
      tracker.reconcile(pid: left.pid, listed: [left, right], alive: nil, replaced: [left])
      #expect(tracker.isPresent(left))
    }
    #expect(resolve(target) == nil)
  }

  @Test func expiredBurstIsReportedOnceAndPromptCommandsStillRun() throws {
    var (session, desktop) = try fixture.start()
    let now = ContinuousClock.now
    var gate = ActionAgeGate()
    var reports: [String] = []
    let context = ActionContext(frames: [
      WindowFrame(left, CGRect(x: 0, y: 0, width: 500, height: 800)),
      WindowFrame(right, CGRect(x: 500, y: 0, width: 500, height: 800)),
    ])
    func report(_ message: String) { reports.append(message) }
    func run(_ action: WindowAction, age: Duration) -> ActionStep? {
      var step: ActionStep?
      gate.run(queuedAt: now - age, now: now, report: report) {
        step = session.beginAction(action, context: context, desktop: desktop).0
      }
      return step
    }
    let key = try #require(ShortcutAction.named("focus-right")?.action)
    for _ in 0..<5 { #expect(run(key, age: .milliseconds(1001)) == nil) }
    #expect(session.model.focusTarget == left)
    #expect(reports.count == 1 && reports[0].contains("Dropped"))
    #expect(run(key, age: .seconds(1)) == .focus(right))
    #expect(run(.focusWindow(left), age: .zero) == .focus(left))
    let wider = run(.resize(.columns, by: 50), age: .milliseconds(1))
    #expect(wider == .resize(left, .columns, by: 50))
    #expect(reports.count == 1)
    #expect(run(key, age: .seconds(2)) == nil)
    #expect(reports.count == 2)
  }
}
