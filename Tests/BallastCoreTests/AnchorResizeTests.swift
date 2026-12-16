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

    mutating func prepare(_ step: ActionStep = .none) throws -> LayoutPass {
      let space = try #require(session.model.space(fixture.one))
      let key = LayoutKey(space: space.id, screen: 1)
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
        space: space, screen: 1, layout: layout, state: session.layoutStates[key] ?? .init(),
        input: input
      ) { state, input in
        if case .resize(let window, let axis, let delta, let edge) = step {
          state.resize(window, axis: axis, by: delta, edge: edge, in: &input)
        }
      }
    }

    mutating func place(_ pass: LayoutPass) throws {
      var report = FrameReport()
      let desktop = desktop
      let animated = animated
      var applier = applier
      defer { self.applier = applier }
      let result = session.place(
        pass, desktop: desktop, resizeAccepted: { pass.acceptsResize(report) },
        apply: { _ in
          applier.apply(
            pass.placed, current: desktop.client.frames, now: 1, client: desktop.client,
            report: &report, animated: animated)
        })
      _ = try result.get()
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
      #expect(rig.session.anchors == [window: .init(width: width / 1000, height: 0.25)])
      #expect(rig.desktop.client.frames[window]?.width == start.width)
      #expect(rig.applier.destination(window)?.width == width)
    }
    let saved = try rig.desktop.store.load().spaces.flatMap(\.anchors)
    #expect(saved.first?.anchor == WindowAnchor(width: 0.55, height: 0.25))
    var report = FrameReport()
    rig.applier.advance(now: 2, client: rig.desktop.client, report: &report, finish: true)
    let final = try #require(rig.desktop.client.frames[window])
    #expect(rig.applier.note(window, frame: final) == .own)
    try rig.run()
    #expect(rig.session.anchors[window] == saved.first?.anchor)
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
    let key = LayoutKey(space: rig.fixture.one, screen: 1)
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
