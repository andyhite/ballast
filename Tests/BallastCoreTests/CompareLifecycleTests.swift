import BallastCore
import CoreGraphics
import Testing

@Suite struct CompareLifecycleTests {
  private let fixture = SpaceTransitionTests()
  private let first = WindowID(pid: 10, number: 1)
  private let sibling = WindowID(pid: 10, number: 2)
  private let hidden = WindowID(pid: 20, number: 1)
  private let remote = remoteWindow

  @Test func callbacksBelongToOnePresentationAndEscapeOnlyCancelsPicking() throws {
    var (spaces, desktop) = try fixture.start()
    let before = try desktop.store.load()
    let frames = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    let old = try #require(spaces.comparison.id)
    #expect(spaces.comparison.handlesEscape)
    #expect(!spaces.isPlainFocus(sibling))
    try spaces.updateComparison(.escape, id: old, desktop: desktop)
    #expect(desktop.client.frames == frames && desktop.activated == [first])
    #expect(throws: CompareRefusal.wrongPhase) {
      try spaces.updateComparison(.dismiss, id: old, desktop: desktop)
    }
    try spaces.startComparison(focused: first, desktop: desktop)
    let current = try #require(spaces.comparison.id)
    #expect(throws: CompareRefusal.wrongPhase) {
      try spaces.updateComparison(.select(sibling), id: old, desktop: desktop)
    }
    try spaces.updateComparison(.select(remote), id: current, desktop: desktop)
    let pair = spaces.comparison
    let split = desktop.client.frames
    #expect(!pair.handlesEscape)
    #expect(!spaces.isPlainFocus(sibling))
    try spaces.updateComparison(.escape, id: current, desktop: desktop)
    for callback in [CompareSession.Callback.resize(80), .dismiss, .escape] {
      #expect(throws: CompareRefusal.wrongPhase) {
        try spaces.updateComparison(callback, id: old, desktop: desktop)
      }
    }
    #expect(spaces.comparison == pair && desktop.client.frames == split)
    #expect(desktop.reserved.count == 1)
    try spaces.updateComparison(.dismiss, id: current, desktop: desktop)
    #expect(desktop.activated == [first, remote, first])
    #expect(spaces.comparison.phase == .idle && desktop.client.frames == frames)
    #expect(desktop.reserved.count == 2 && desktop.reserved.last == .some(nil))
    #expect(try desktop.store.load() == before)
  }

  @Test(arguments: [true, false])
  func windowCommandsOnlyApplyWithOriginalFocus(partnerFocused: Bool) throws {
    let actions: [WindowAction] = [
      .send(to: fixture.three, follow: false), .reorder(first, to: 1), .toggleFloat,
      .groupWindow(first, with: sibling),
    ]
    for action in actions {
      var (spaces, desktop) = try fixture.start()
      let frames = desktop.client.frames
      let before = spaces.model
      try spaces.startComparison(focused: first, desktop: desktop)
      try spaces.selectComparison(hidden, desktop: desktop)
      desktop.comparisonFocus = partnerFocused ? hidden : first
      let (step, _) = spaces.beginAction(action, context: .init(), desktop: desktop)
      #expect(spaces.comparison.phase == .idle)
      #expect(desktop.client.frames == frames)
      if partnerFocused {
        #expect(step == .none)
        #expect(spaces.model == before)
      } else {
        #expect(step != .none)
        #expect(spaces.model != before)
      }
    }
  }

  @Test(arguments: [true, false])
  func spaceNavigationReturnsPanesBeforeShowingDestination(active: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    if active {
      try spaces.selectComparison(remote, desktop: desktop)
      desktop.comparisonFocus = remote
    }
    let (step, rollback) = spaces.beginAction(
      .showSpaceAfter, context: ActionContext(resolution: spaces.setup.current?.resolution),
      desktop: desktop)
    #expect(step == .show(fixture.two) && desktop.client.frames == frames)
    _ = try spaces.show(fixture.two, raise: true, rollback: rollback, desktop: desktop).get()
    #expect(spaces.comparison.phase == .idle && spaces.model.focusTarget == hidden)
    #expect(desktop.activated == (active ? [remote, hidden] : [hidden]))
    #expect(spaces.concealer.concealed[first]?.restore == frames[first])
    #expect(try desktop.store.load().shown == fixture.two.rawValue)
  }

  @Test(arguments: [false, true])
  func emptyNavigationReleasesFocusFromTheReturnedPartner(populated: Bool) throws {
    var fixture = fixture
    let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
    let four = try fixture.config.addSpace()
    var mapping = try #require(fixture.config.mapping(for: docked))
    mapping.assignments[four] = SpaceAssignment(role: .builtIn, layout: .stack)
    fixture.config.setMapping(mapping, for: docked)
    var (spaces, desktop) = try fixture.start()
    let target = WindowID(pid: 40, number: 1)
    if populated {
      spaces.model.adopt(target, into: four)
      desktop.client.frames[target] = desktop.client.frames[first]
      _ = try spaces.showShown(desktop: desktop).get()
    }
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(hidden, desktop: desktop)
    desktop.comparisonFocus = hidden
    let count = desktop.activated.count
    let (step, rollback) = spaces.beginAction(.showSpace(four), context: .init(), desktop: desktop)
    #expect(step == .show(four))
    _ = try spaces.show(four, raise: true, rollback: rollback, desktop: desktop).get()
    #expect(spaces.isShown(four) && spaces.comparison.phase == .idle)
    #expect(spaces.concealer.concealed[hidden] != nil)
    #expect(Array(desktop.activated.dropFirst(count)) == (populated ? [target] : []))
    #expect(desktop.released == (populated ? [] : [[first, sibling, hidden]]))
  }

  @Test(arguments: [false, true])
  func swapAndExchangeInterruptComparisonOnAnotherDisplay(byID: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let target = WindowID(pid: 30, number: 2)
    spaces.model.adopt(target, into: fixture.three)
    let left = CGRect(x: 1000, y: 0, width: 500, height: 800)
    let right = left.offsetBy(dx: 500, dy: 0)
    desktop.client.frames[remote] = left
    desktop.client.frames[target] = right
    let frames = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(sibling, desktop: desktop)
    let pair = spaces.comparison
    spaces.model.focus(remote)
    let before = spaces.model
    let context = ActionContext(frames: [WindowFrame(remote, left), WindowFrame(target, right)])
    let (step, rollback) = spaces.beginAction(
      byID ? .exchange(target) : .swap(.right), context: context, desktop: desktop)
    #expect(step == .arrange && rollback.model == before)
    #expect(spaces.model.space(fixture.three)?.windows == [target, remote])
    #expect(spaces.comparison.needsPlacement(after: pair, desktop: desktop))
    #expect(desktop.client.frames == frames)
  }

  @Test func pairFocusAndTransientFocusNeverNavigateHome() throws {
    var (spaces, desktop) = try fixture.start()
    let model = spaces.model
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(hidden, desktop: desktop)
    let pair = spaces.comparison
    for focused in [first, nil, hidden, nil] {
      desktop.comparisonFocus = focused
      let ended = spaces.endComparisonIfFocusMoved(desktop: desktop)
      #expect(!ended && spaces.comparison == pair)
    }
    desktop.comparisonFocus = hidden
    let (step, _) = spaces.beginAction(
      .focusWindow(hidden), context: ActionContext(), desktop: desktop)
    #expect(step == .none && desktop.activated == [hidden, hidden])
    #expect(spaces.model == model && !spaces.isShown(fixture.two))
    #expect(spaces.comparison == pair && spaces.concealer.concealed[hidden] == nil)
  }

  enum ExitPath: CaseIterable { case focusKey, appBar, dismiss, click, close }

  @Test(arguments: ExitPath.allCases)
  func releasedHomesApplyTheCurrentLayoutAndMembership(_ path: ExitPath) throws {
    var (spaces, desktop) = try fixture.start()
    let closed = WindowID(pid: 30, number: 2)
    let opened = WindowID(pid: 10, number: 3)
    spaces.model.adopt(closed, into: fixture.three)
    desktop.client.frames[closed] = desktop.client.frames[remote]
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    let pair = spaces.comparison
    spaces.remove(closed)
    spaces.model.adopt(opened, into: fixture.one)
    desktop.client.frames[opened] = desktop.client.frames[first]
    #expect(!spaces.comparison.needsPlacement(after: pair, desktop: desktop))
    #expect(spaces.reservesLayout(fixture.one) && spaces.reservesLayout(fixture.three))

    switch path {
    case .focusKey, .appBar:
      let context = ActionContext(frames: [
        WindowFrame(first, CGRect(x: 0, y: 0, width: 500, height: 800)),
        WindowFrame(sibling, CGRect(x: 500, y: 0, width: 500, height: 800)),
      ])
      let (step, _) = spaces.beginAction(
        path == .focusKey ? .focus(.right) : .focusWindow(sibling), context: context,
        desktop: desktop)
      #expect(step == .focus(sibling))
    case .dismiss:
      try spaces.updateComparison(.dismiss, id: #require(pair.id), desktop: desktop)
    case .click:
      desktop.comparisonFocus = sibling
      spaces.endComparisonIfFocusMoved(desktop: desktop)
    case .close:
      spaces.remove(first)
      spaces.endComparison(.interrupted, desktop: desktop)
    }
    try #require(spaces.comparison.needsPlacement(after: pair, desktop: desktop))
    let plan = try #require(spaces.plan(screens: desktop.screens))
    for target in plan.targets {
      let space = try #require(spaces.model.space(target.space))
      let pass = LayoutPass(
        space: space, screen: target.screen.id,
        role: target.screen.id == 1 ? .builtIn : .external(1), layout: .grid,
        state: SpaceLayoutState(),
        input: LayoutInput(bounds: target.screen.visible, windows: space.windows))
      _ = try spaces.place(pass, desktop: desktop) { _ in
        var applier = FrameApplier()
        var report = FrameReport()
        applier.apply(
          pass.placed, current: desktop.client.frames, now: 0, client: desktop.client,
          report: &report)
      }.get()
      let key = LayoutKey(space: space.id, role: target.screen.id == 1 ? .builtIn : .external(1))
      #expect(spaces.layoutStates[key]?.layout == .grid)
    }
    #expect(spaces.placedFrames[fixture.one]?.contains { $0.window == opened } == true)
    #expect(desktop.client.frames[remote] == desktop.screens[1].visible)
    #expect(!spaces.comparison.needsPlacement(after: spaces.comparison, desktop: desktop))
  }

  @Test func displayEventDuringResizeDefersTheSecondWriteAndRejectsLateDismissal() throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    let id = try #require(spaces.comparison.id)
    let pairBeforeResize = spaces.comparison
    let moved = desktop.client.moved.count
    desktop.client.beforeWrite = { [weak desktop] _ in desktop?.displaysChange = true }
    #expect(throws: CompareRefusal.wrongPhase) {
      try spaces.updateComparison(.resize(50), id: id, desktop: desktop)
    }
    #expect(desktop.client.moved.dropFirst(moved) == [first])
    #expect(desktop.reserved.last == .some(nil) && spaces.comparison.id == nil)
    #expect(!spaces.comparison.needsPlacement(after: pairBeforeResize, desktop: desktop))
    #expect(spaces.pendingComparisonReturns == [first, remote])
    desktop.client.beforeWrite = nil
    desktop.displaysChange = false
    #expect(throws: CompareRefusal.wrongPhase) {
      try spaces.updateComparison(.dismiss, id: id, desktop: desktop)
    }
    spaces.endComparison(.interrupted, desktop: desktop)
    #expect(desktop.client.frames == frames && desktop.activated == [remote])
  }

  @Test(arguments: [CompareSession.Callback.resize(60), .dismiss, .select(remoteWindow)])
  func focusDuringWritesWinsOverCompare(callback: CompareSession.Callback) throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    let id = try #require(spaces.comparison.id)
    if case .select = callback {
      desktop.comparisonFocus = first
    } else {
      try spaces.selectComparison(remote, desktop: desktop)
      desktop.comparisonFocus = remote
    }
    let activations = desktop.activated
    desktop.client.beforeWrite = { [weak desktop] _ in desktop?.comparisonFocus = sibling }
    try spaces.updateComparison(callback, id: id, desktop: desktop)
    #expect(spaces.comparison.phase == .idle && desktop.client.frames == frames)
    #expect(desktop.activated == activations && desktop.reserved.last == .some(nil))
    let outcome = spaces.focus(sibling, desktop: desktop)
    #expect(outcome == .focused && spaces.model.focusTarget == sibling)
  }

  @Test func laterFocusDuringSpaceNavigationSupersedesTheShortcut() throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    desktop.comparisonFocus = remote
    desktop.client.beforeWrite = { [weak desktop] _ in desktop?.comparisonFocus = sibling }
    let (step, _) = spaces.beginAction(
      .showSpace(fixture.two), context: ActionContext(), desktop: desktop)
    #expect(step == .none && spaces.isShown(fixture.one))
    #expect(desktop.client.frames == frames && desktop.activated == [remote])
    #expect(spaces.comparison.phase == .idle && desktop.reserved.last == .some(nil))
  }

  enum Click: CaseIterable { case reveal, activation }

  @Test(arguments: [false, true], Click.allCases)
  func laterClickOnOtherDisplayWinsThroughActivation(active: Bool, click: Click) throws {
    var (spaces, desktop) = try fixture.start()
    let third = WindowID(pid: 40, number: 1)
    spaces.model.adopt(third, into: fixture.three)
    desktop.client.frames[third] = CGRect(x: 1700, y: 100, width: 300, height: 400)
    try spaces.startComparison(focused: first, desktop: desktop)
    if active { try spaces.selectComparison(remote, desktop: desktop) }
    desktop.comparisonFocus = active ? remote : first
    let activations = desktop.activated
    let (step, rollback) = spaces.beginAction(
      .showSpace(fixture.two), context: ActionContext(), desktop: desktop)
    try #require(step == .show(fixture.two))
    switch click {
    case .reveal:
      desktop.client.beforeWrite = { [weak desktop] id in
        if id == hidden { desktop?.comparisonFocus = third }
      }
    case .activation:
      desktop.beforeActivation = { [weak desktop] in desktop?.comparisonFocus = third }
    }
    _ = try spaces.show(fixture.two, raise: true, rollback: rollback, desktop: desktop).get()
    #expect(desktop.comparisonFocus == third && desktop.activated == activations)
    #expect(spaces.isShown(fixture.two) && spaces.comparison.phase == .idle)
    let outcome = spaces.focus(third, desktop: desktop)
    #expect(outcome == .focused && spaces.model.focusTarget == third)
  }

  @Test func followingASendDoesNotOverrideALaterClick() throws {
    var (spaces, desktop) = try fixture.start()
    try spaces.startComparison(focused: first, desktop: desktop)
    let (step, rollback) = spaces.beginAction(
      .send(to: fixture.two, follow: true), context: ActionContext(), desktop: desktop)
    try #require(step == .send(first, from: fixture.one, at: 0, to: fixture.two, follow: true))
    desktop.client.beforeWrite = { [weak desktop] id in
      if id == hidden { desktop?.comparisonFocus = remote }
    }
    let (sent, followed) = spaces.send(
      first, from: fixture.one, to: fixture.two, follow: true, rollback: rollback, desktop: desktop)
    guard case .failure(.failed(let failure)) = sent else {
      Issue.record("Expected the later click to cancel activation, got \(sent)")
      return
    }
    #expect(failure.step == .focus && failure.window == first && followed == nil)
    #expect(spaces.model == rollback.model && spaces.setup.visible == rollback.visible)
    #expect(desktop.comparisonFocus == remote && desktop.activated.isEmpty)
  }

  @Test func externalFocusOnHiddenSpaceReturnsThePairWithoutRaisingAnything() throws {
    var (spaces, desktop) = try fixture.start()
    let home = desktop.client.frames[first]
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    desktop.comparisonFocus = hidden
    spaces.endComparisonIfFocusMoved(desktop: desktop)
    let outcome = spaces.focus(hidden, desktop: desktop)
    guard case .switched(.success) = outcome else {
      Issue.record("Expected the new foreground window’s Space to be shown")
      return
    }
    #expect(spaces.model.focusTarget == hidden && spaces.isShown(fixture.two))
    #expect(spaces.concealer.concealed[first]?.restore == home)
    #expect(desktop.activated == [remote] && desktop.reserved.last == .some(nil))
  }

  @Test(arguments: [true, false])
  func arrivalUsesItsRuleButOnlyActualFocusEndsCompare(active: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let newcomer = WindowID(pid: 30, number: 3)
    desktop.client.frames[newcomer] = desktop.client.frames[remote]
    try spaces.startComparison(focused: first, desktop: desktop)
    if active { try spaces.selectComparison(hidden, desktop: desktop) }
    let pair = spaces.comparison
    let activations = desktop.activated
    var recovery = Recovery()
    spaces.apply(
      WindowDelta(added: [newcomer]),
      decisions: [newcomer: .place(space: fixture.three, floating: true)], fixed: [],
      recovery: &recovery, key: desktop.key)
    desktop.comparisonFocus = first
    spaces.endComparisonIfFocusMoved(desktop: desktop)
    _ = try spaces.showShown(desktop: desktop).get()
    #expect(spaces.model.space(fixture.three)?.floating == [newcomer])
    #expect(spaces.comparison == pair && !spaces.isComparing(newcomer))
    desktop.comparisonFocus = newcomer
    spaces.endComparisonIfFocusMoved(desktop: desktop)
    let result = spaces.focus(newcomer, desktop: desktop)
    #expect(result == .focused && spaces.model.focusTarget == newcomer)
    #expect(spaces.comparison.phase == .idle && desktop.activated == activations)
    #expect(spaces.concealer.concealed[hidden] != nil)
  }
}

private let remoteWindow = WindowID(pid: 30, number: 1)
