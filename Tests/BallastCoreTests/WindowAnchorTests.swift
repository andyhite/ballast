import CoreGraphics
import Testing

@testable import BallastCore

@Suite struct WindowAnchorTests {
  private struct Rig {
    let fixture = SpaceTransitionTests()
    var session: SpaceSession
    let desktop: ScriptedDesktop
    var tracker = WindowTracker()
    let name: WindowName
    let neighbor: WindowID
    var window: WindowID { name.window }
    var saved: WindowAnchor? { session.anchors[window] }

    init() throws {
      (session, desktop) = try fixture.start()
      let windows = try #require(session.model.space(fixture.one)?.windows)
      tracker.reconcile(pid: windows[0].pid, listed: windows, alive: nil)
      name = try #require(tracker.name(of: windows[0]))
      neighbor = windows[1]
    }

    mutating func update(_ change: WindowAnchor.Change) -> Bool {
      session.updateAnchor(of: name, change: change, tracker: tracker)
    }

    mutating func place(
      _ layout: LayoutName = .stack, ratio: CGFloat = 0.5, width: CGFloat = 1000,
      minimum: CGFloat = 0, maximize: Bool = false
    ) throws {
      let space = try #require(session.model.space(fixture.one))
      var input = LayoutInput(
        bounds: CGRect(x: -1000, y: 0, width: width, height: 800), windows: space.windows,
        floating: space.floating, minimums: [neighbor: CGSize(width: minimum, height: 40)],
        frames: desktop.client.frames)
      input.anchors = session.anchors
      var state = SpaceLayoutState(layout: layout, primaryRatio: ratio)
      if maximize { state.toggleMaximize(window) }
      session.commit(
        LayoutPass(space: space, screen: 1, layout: layout, state: state, input: input))
    }

    mutating func reconcile(_ listed: [WindowID]?, alive: Set<WindowID>?, replace: Bool = false) {
      let delta = tracker.reconcile(
        pid: window.pid, listed: listed, alive: alive, replaced: replace ? [window] : [])
      var recovery = Recovery()
      session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: desktop.key)
    }
  }

  @Test func intentionalChangesLearnOnlySelectedAxesFromCommittedTargets() throws {
    var rig = try Rig()
    #expect(rig.update(.preserve(.width)) == false)
    // AX still reports a different, intermediate size.
    try rig.place(width: 1001)
    #expect(rig.update(.resized(.width)) == false)
    #expect(rig.update(.preserve(.width)) == true)
    let target = try #require(rig.session.placedFrames[rig.fixture.one]?.first?.frame)
    #expect(target.width != rig.desktop.client.frames[rig.window]?.width)
    let first = WindowAnchor(width: target.width / 1001, height: nil)
    #expect(rig.saved == first)
    try rig.place(ratio: 0.3)
    #expect(rig.update(.preserve(.width)) == false)
    #expect(rig.update(.preserve([.width, .height])) == true)
    #expect(rig.saved == WindowAnchor(width: first.width, height: 1))
    try rig.place(.grid)
    #expect(rig.update(.resized(.width)) == true)
    #expect(rig.saved == WindowAnchor(width: 0.5, height: 1))
    #expect(rig.update(.preserve(.height)) == true)
    try rig.place(.stack, ratio: 0.6)
    #expect(rig.update(.resized(.width)) == false)
    #expect(rig.saved == WindowAnchor(width: nil, height: 1))
    #expect(rig.update(.preserve([])) == true)
    #expect(rig.session.anchors.isEmpty)
  }

  @Test func halfWidthTravelsBetweenPointSpacesWithoutLearningAConstraint() throws {
    var rig = try Rig()
    var config = rig.fixture.config
    config.outerGap = 10
    config.innerGap = 0
    func screen(_ id: UInt32, x: CGFloat, pixels: CGFloat, scale: CGFloat) -> ScreenArea {
      let frame = CGRect(x: x, y: 0, width: pixels / scale, height: 860)
      return ScreenArea(id: id, frame: frame, visible: frame, primaryHeight: 860, bars: true)
    }
    let large = screen(1, x: 0, pixels: 3640, scale: 2)
    let small = screen(20, x: 1820, pixels: 1220, scale: 1)
    rig.desktop.screens = [large, small]
    let space = try #require(rig.session.model.space(rig.fixture.one))
    let input = LayoutInput(
      screen: large, screens: rig.desktop.screens, config: config, windows: space.windows,
      floating: [], minimums: [:], frames: rig.desktop.client.frames)
    let pass = LayoutPass(space: space, screen: 1, layout: .stack, state: .init(), input: input)
    rig.session.commit(pass)
    #expect(pass.placed.first?.frame.size == CGSize(width: 900, height: 800))
    #expect(rig.update(.preserve([.width, .height])) == true)
    let original = WindowAnchor(width: 0.5, height: 1)
    #expect(rig.saved == original)
    for (destination, expected) in [(rig.fixture.three, 600), (rig.fixture.two, 900)] {
      _ = try rig.session.moveSpace(toDisplayOf: destination, desktop: rig.desktop, config: config)
        .get()
      #expect(rig.desktop.client.frames[rig.window]?.width == CGFloat(expected))
      #expect(rig.saved == original)
    }
    try rig.place(width: 1800, minimum: 1100)
    #expect(rig.session.placedFrames[space.id]?.first?.frame.width == 700)
    #expect(rig.saved == original)
    try rig.place(width: 1800)
    #expect(rig.session.placedFrames[space.id]?.first?.frame.width == 900)
    #expect(rig.saved == original)
  }

  @Test func restartUsesTodaysWorkAreaNotTheLastConstrainedFrame() throws {
    var rig = try Rig()
    try rig.place(width: 1800)
    #expect(rig.update(.preserve(.width)) == true)
    try rig.place(width: 1800, minimum: 1100)
    let actual = try #require(rig.session.placedFrames[rig.fixture.one]?.first?.frame)
    #expect(actual.width == 700)
    try #require(rig.session.save(pending: [rig.window: actual], to: rig.desktop))
    var recovery = Recovery(try rig.desktop.store.load())
    var next = SpaceSession(model: SpaceModel(configuration: rig.fixture.config))
    next.apply(
      WindowDelta(added: [rig.neighbor, rig.window]), decisions: [:], fixed: [],
      recovery: &recovery, key: rig.desktop.key)
    let space = try #require(next.model.space(rig.fixture.one))
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1260, height: 800), reserved: EdgeInsets(left: 40),
      gap: 12, outerGap: 10, windows: space.windows)
    input.anchors = next.anchors
    let (area, gap) = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    let split = LayoutGeometry.anchoredSplit(
      origin: area.minX, length: area.width, usableLength: area.width,
      minimums: [100, 100], weights: [3, 1], gap: gap,
      fractions: space.windows.map { input.anchor(for: [$0])?.width })
    #expect(split?.first?.requested == 600)
    #expect(split?.first?.length == 600)
  }

  @Test func invalidAndSuspendedPlacementsCannotReplaceAnAnchor() throws {
    var rig = try Rig()
    try rig.place(ratio: 0.4)
    #expect(rig.update(.preserve(.width)) == true)
    try rig.place(width: 0)
    #expect(rig.update(.preserve(.height)) == false)
    for layout in [LayoutName.monocle, .floating, .stack] {
      try rig.place(layout, maximize: layout == .stack)
      #expect(rig.update(.resized(.width)) == false)
    }
    rig.session.model.setFloating(rig.window, true)
    try rig.place()
    #expect(rig.update(.resized(.width)) == false)
    #expect(rig.saved == WindowAnchor(width: 0.4, height: nil))
  }

  @Test(arguments: [LayoutName.scrolling, .bsp, .floating, .monocle, .stack])
  func temporaryFramesSuspendBothAxesAndRestoreOnTheNewDisplay(_ layout: LayoutName) throws {
    var rig = try Rig()
    let saved = WindowAnchor(width: 901 / 1800, height: 0.375)
    rig.session.anchors[rig.window] = saved
    try rig.place(.scrolling, width: 1800)
    #expect(rig.session.anchorOutcome(for: rig.window)?.width?.length == 901)

    let floated = layout == .scrolling || layout == .bsp
    if floated { rig.session.model.setFloating(rig.window, true) }
    for width: CGFloat in [1800, 1200] {
      try rig.place(layout, width: width, maximize: layout == .stack)
      let outcome = try #require(rig.session.anchorOutcome(for: rig.window))
      #expect(outcome.width?.constraint == .suspended)
      #expect(outcome.height?.constraint == .suspended)
      #expect(outcome.width?.requested == 901 / 1800 * width)
      #expect(outcome.height?.requested == 300)
      let floating = floated || layout == .floating
      #expect(outcome.width?.length == (floating ? 600 : width))
      #expect(outcome.height?.length == (floating ? 400 : 800))
      #expect(rig.update(.resized([.width, .height])) == false)
      #expect(rig.saved == saved)
    }
    if floated { rig.session.model.setFloating(rig.window, false) }
    try rig.place(.scrolling, width: 1200)
    let restored = try #require(rig.session.anchorOutcome(for: rig.window))
    #expect(restored.width?.length == 601 && restored.width?.constraint == nil)
    #expect(restored.height?.constraint == .suspended)
    try rig.place(.bsp, width: 600)
    let portrait = try #require(rig.session.anchorOutcome(for: rig.window))
    #expect(portrait.height?.length == 300 && portrait.height?.constraint == nil)
    #expect(rig.saved == saved)
  }

  @Test func movingTheSpaceDuringMonocleRestoresScrollingOnTheDestination() throws {
    var rig = try Rig()
    let id = rig.fixture.one
    let saved = WindowAnchor(width: 0.625, height: nil)
    rig.session.anchors[rig.window] = saved
    let resolved = try #require(rig.session.setup.current?.resolution.spaces[id])
    var working = WorkingLayouts()
    working.set(.scrolling, for: id, resolved: resolved)
    working.toggleMonocle(id, resolved: resolved)
    try rig.place(.monocle)

    let frame = CGRect(x: 1000, y: -800, width: 1200, height: 800)
    let screen = ScreenArea(id: 20, frame: frame, visible: frame, primaryHeight: 0)
    rig.desktop.screens[1] = screen
    var config = rig.fixture.config
    config.outerGap = 0
    _ = try rig.session.moveSpace(
      toDisplayOf: rig.fixture.three, desktop: rig.desktop, config: config, working: working
    ).get()
    #expect(rig.desktop.client.frames[rig.window]?.width == 1200)
    #expect(rig.session.anchorOutcome(for: rig.window)?.width?.constraint == .suspended)

    working.toggleMonocle(id, resolved: resolved)
    let space = try #require(rig.session.model.space(id))
    let state = try #require(rig.session.layoutStates[LayoutKey(space: id, screen: screen.id)])
    let input = LayoutInput(
      screen: screen, screens: rig.desktop.screens, config: config, windows: space.windows,
      floating: [], minimums: [:], frames: rig.desktop.client.frames, anchors: rig.session.anchors)
    let pass = LayoutPass(
      space: space, screen: screen.id, layout: working.layout(of: id, resolved: resolved),
      state: state, input: input)
    rig.session.commit(pass)
    #expect(pass.placed.first?.frame.width == 750)
    #expect(rig.session.anchorOutcome(for: rig.window)?.width?.requested == 750)
    #expect(rig.saved == saved)
  }

  @Test func hidingAndIncompleteListingsKeepAnchorsUntilConfirmedClosure() throws {
    var rig = try Rig()
    try rig.place()
    #expect(rig.update(.preserve(.width)) == true)
    let saved = rig.saved
    _ = try rig.session.show(rig.fixture.two, raise: false, desktop: rig.desktop).get()
    #expect(rig.session.concealer.concealed[rig.window] != nil)
    #expect(rig.update(.preserve([.width, .height])) == false)
    _ = try rig.session.show(rig.fixture.one, raise: false, desktop: rig.desktop).get()
    rig.reconcile([rig.neighbor], alive: [rig.window, rig.neighbor])
    #expect(rig.update(.preserve(.height)) == false)
    rig.reconcile(nil, alive: nil)
    rig.reconcile([rig.neighbor], alive: [])
    #expect(rig.saved == saved)
    rig.reconcile([rig.window, rig.neighbor], alive: nil)
    #expect(rig.saved == saved)
    for _ in 0..<WindowTracker.closureMisses { rig.reconcile([rig.neighbor], alive: []) }
    #expect(rig.saved == nil)
    rig.reconcile([rig.window, rig.neighbor], alive: nil)
    try rig.place()
    #expect(rig.update(.preserve(.width)) == false)
  }

  @Test func replacementRetiresTheOldLifetimeEvenWhenTheSpaceSlotSurvives() throws {
    var rig = try Rig()
    try rig.place()
    #expect(rig.update(.preserve(.width)) == true)
    rig.reconcile([rig.window, rig.neighbor], alive: nil, replace: true)
    #expect(rig.saved == nil)
    let replacement = try #require(rig.tracker.name(of: rig.window))
    try rig.place(ratio: 0.7)
    let changed = rig.session.updateAnchor(
      of: replacement, change: .preserve(.width), tracker: rig.tracker)
    #expect(changed)
    #expect(rig.update(.preserve([])) == false)
    #expect(rig.saved == WindowAnchor(width: 0.7, height: nil))
  }

  @Test func onlyAnIntentionalHeightChangeReplacesTheStoredShare() throws {
    var rig = try Rig()
    try rig.place()
    #expect(rig.update(.preserve([.width, .height])) == true)
    let space = try #require(rig.session.model.space(rig.fixture.one))
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1200, height: 880),
      reserved: EdgeInsets(top: 40), gap: 14, outerGap: 20, windows: space.windows)
    input.preferences.gridColumns = 1
    rig.session.commit(
      LayoutPass(space: space, screen: 1, layout: .grid, state: .init(), input: input))
    #expect(rig.update(.resized(.height)) == true)
    let saved = WindowAnchor(width: 0.5, height: 393 / 800)
    #expect(rig.saved == saved)
    try rig.place(.scrolling)
    #expect(rig.update(.resized(.height)) == false)
    try rig.place(ratio: 0.3)
    try rig.session.startComparison(focused: rig.window, desktop: rig.desktop)
    #expect(rig.update(.resized([.width, .height])) == false)
    #expect(rig.saved == saved)
  }
}
