import BallastCore
import CoreGraphics
import Foundation
import Testing

// Cross-Space drops: a miniature drag becomes a SpaceDrop, WindowActions.begin validates it
// against the live model without changing it, and SpaceSession.drop commits the membership,
// the windows' places and the file together. These cases never refuse the desktop; a refused
// move is covered with the other switch failures.

private func w(_ pid: Int32, _ n: Int) -> WindowID { WindowID(pid: pid, number: n) }
private let (a1, a2, b1, b2, c1) = (w(10, 1), w(10, 2), w(20, 1), w(20, 2), w(30, 1))
private let everyone = [a1, a2, b1, b2, c1]

/// Laptop shows one (a1, a2), two (b1, b2) is hidden, the monitor shows three (c1), all
/// tracked. Same-app pairs: a1/a2 and b1/b2.
struct DropRig {
  let fixture = SpaceTransitionTests()
  var session: SpaceSession
  let desktop: ScriptedDesktop
  var tracker = TrackedApps()

  var one: SpaceID { fixture.one }
  var two: SpaceID { fixture.two }
  var three: SpaceID { fixture.three }

  init() throws {
    (session, desktop) = try fixture.start()
    for pid in Set(everyone.map(\.pid)) {
      tracker.reconcile(
        pid: pid, listed: everyone.filter { $0.pid == pid }, alive: Set(everyone))
    }
  }

  func drop(_ window: WindowID, to space: SpaceID, _ target: SpaceMiniature.Target) throws
    -> SpaceDrop
  {
    let miniature = try #require(session.miniature(dragging: window, to: space, desktop: desktop))
    return try #require(miniature.drop(target, name: tracker.name(of:)))
  }

  /// Drops and commits; the drop itself is checked by the caller.
  mutating func commit(_ window: WindowID, to space: SpaceID, _ target: SpaceMiniature.Target)
    throws -> SwitchReport
  {
    let drop = try drop(window, to: space, target)
    return try session.drop(drop, tracker: tracker, desktop: desktop).get()
  }

  func windows(_ space: SpaceID) -> [WindowID]? { session.model.space(space)?.windows }

  func frame(_ window: WindowID) -> CGRect? { desktop.client.frames[window] }

  func isParked(_ window: WindowID) -> Bool {
    frame(window).map { Concealer.exposure($0, on: desktop.screens) == 0 } ?? false
  }

  func shows(_ window: WindowID, on screen: Int) -> Bool {
    frame(window).map { desktop.screens[screen].visible.contains($0) } ?? false
  }
}

@Suite struct SpaceDropTests {
  // MARK: Hidden destinations

  @Test(arguments: [
    (SpaceMiniature.Target.before(b1), [a2, b1, b2]),
    (.after(b1), [b1, a2, b2]),
    (.append, [b1, b2, a2]),
  ])
  func aHiddenDestinationTakesTheWindowAtTheTargetAndHidesIt(
    target: SpaceMiniature.Target, order: [WindowID]
  ) throws {
    var rig = try DropRig()
    let home = try #require(rig.frame(a2))
    let report = try rig.commit(a2, to: rig.two, target)
    #expect(report.concealed == [a2] && report.revealed.isEmpty)
    #expect(rig.windows(rig.two) == order && rig.windows(rig.one) == [a1])
    #expect(rig.isParked(a2) && rig.session.concealer.concealed[a2]?.restore == home)
    #expect(rig.shows(a1, on: 0))
    #expect(rig.session.model.focusTarget == a1 && rig.desktop.activated.isEmpty)
    #expect(rig.desktop.released.isEmpty)
    #expect(rig.session.setup.visible == [.builtIn: rig.one, .external(1): rig.three])
    let saved = try rig.desktop.store.load()
    #expect(Set(saved.hidden.map(\.window.id)) == [a2, b1, b2])
  }

  @Test func aCommittedDropReportsOnlyItsShownSpaces() throws {
    var rig = try DropRig()
    var drop = try rig.drop(a1, to: rig.two, .exchange(b1))
    _ = try rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop).get()
    #expect(rig.session.shownSpaces(affectedBy: drop) == [rig.one])
    rig = try DropRig()
    drop = try rig.drop(a1, to: rig.three, .append)
    _ = try rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop).get()
    #expect(rig.session.shownSpaces(affectedBy: drop) == [rig.one, rig.three])
    rig = try DropRig()
    drop = try rig.drop(a1, to: rig.three, .exchange(c1))
    _ = try rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop).get()
    #expect(rig.session.shownSpaces(affectedBy: drop) == [rig.one, rig.three])
  }

  @Test func dragFromTheFocusedWindowActivatesTheSourcesNextOne() throws {
    var rig = try DropRig()
    let report = try rig.commit(a1, to: rig.two, .append)
    #expect(report.concealed == [a1])
    #expect(rig.session.model.focusTarget == a2 && rig.desktop.activated == [a2])
  }

  enum Exclusion: CaseIterable { case absent, minimized, fullscreen, hidden }

  @Test(arguments: Exclusion.allCases, [false, true])
  func leavingWithoutASourceTileReleasesFocus(exclusion: Exclusion, send: Bool) throws {
    var rig = try DropRig()
    switch exclusion {
    case .absent: rig.session.model.remove(a2)
    case .minimized: rig.desktop.client.minimized = [a2]
    case .fullscreen: rig.desktop.fullscreen = [a2]
    case .hidden:
      rig.session.model.remove(a2)
      rig.session.model.move(c1, to: rig.one)
      rig.session.model.focus(a1)
      rig.desktop.hiddenApps = [c1.pid]
    }
    try moveFocused(&rig, send: send)
    #expect(rig.desktop.activated.isEmpty)
    #expect(rig.desktop.released == [[a1]])
    #expect(rig.session.model.spaceID(containing: a1) == rig.two)
    #expect(rig.isParked(a1))
  }

  @Test(arguments: [false, true])
  func leavingSkipsAMinimizedSiblingForAnOlderTile(send: Bool) throws {
    var rig = try DropRig()
    rig.session.model.move(c1, to: rig.one)
    rig.session.model.focus(a2)
    rig.session.model.focus(a1)
    rig.desktop.client.minimized = [a2]
    try moveFocused(&rig, send: send)
    #expect(rig.desktop.activated == [c1])
    #expect(rig.desktop.released.isEmpty)
    #expect(rig.session.model.focusTarget == c1)
  }

  @Test(arguments: [false, true])
  func refusedFocusReleaseRestoresTheLastWindow(send: Bool) throws {
    var rig = try DropRig()
    rig.session.model.remove(a2)
    let before = rig.session.model
    let frame = rig.frame(a1)
    rig.desktop.refusesFocus = true
    do {
      try moveFocused(&rig, send: send)
      Issue.record("The focused window stayed parked")
    } catch TransitionRefusal.failed(let failure) {
      #expect(failure.step == .focus && failure.window == a1 && failure.stranded.isEmpty)
    }
    #expect(rig.session.model == before && rig.frame(a1) == frame)
    #expect(rig.session.concealer.concealed[a1] == nil)
  }

  private func moveFocused(_ rig: inout DropRig, send: Bool) throws {
    if send {
      let (_, rollback) = rig.fixture.begin(.send(to: rig.two, follow: false), &rig.session)
      _ = try rig.session.send(
        a1, from: rig.one, to: rig.two, follow: false, rollback: rollback, desktop: rig.desktop
      ).sent.get()
    } else {
      _ = try rig.commit(a1, to: rig.two, .append)
    }
  }

  @Test func exchangingWithAHiddenWindowRevealsItInTheDraggedSlot() throws {
    var rig = try DropRig()
    let moves = rig.desktop.client.moved.count
    let report = try rig.commit(a2, to: rig.two, .exchange(b2))
    #expect(report.concealed == [a2] && report.revealed == [b2])
    #expect(rig.windows(rig.one) == [a1, b2] && rig.windows(rig.two) == [b1, a2])
    #expect(rig.shows(b2, on: 0) && rig.isParked(a2) && rig.isParked(b1))
    // The same-app neighbours stay exactly where they were.
    let moved = rig.desktop.client.moved.dropFirst(moves)
    #expect(!moved.contains(b1) && !moved.contains(c1))
    #expect(rig.session.model.focusTarget == a1 && rig.desktop.activated.isEmpty)
  }

  // MARK: Visible destinations

  @Test(arguments: [
    (SpaceMiniature.Target.before(c1), [a2, c1], [a1]),
    (.after(c1), [c1, a2], [a1]),
    (.append, [c1, a2], [a1]),
    (.exchange(c1), [a2], [a1, c1]),
  ])
  func aWindowDropsAcrossMonitorsWithoutTouchingFocus(
    target: SpaceMiniature.Target, monitor: [WindowID], laptop: [WindowID]
  ) throws {
    var rig = try DropRig()
    let report = try rig.commit(a2, to: rig.three, target)
    #expect(report.concealed.isEmpty)
    #expect(rig.windows(rig.three) == monitor && rig.windows(rig.one) == laptop)
    for id in monitor { #expect(rig.shows(id, on: 1), "\(id)") }
    for id in laptop { #expect(rig.shows(id, on: 0), "\(id)") }
    #expect(rig.isParked(b1) && rig.isParked(b2))
    #expect(rig.session.model.focusedSpace == rig.one && rig.session.model.focusTarget == a1)
    #expect(rig.desktop.activated.isEmpty)
  }

  @Test func aWindowFromTheUnfocusedMonitorMovesToTheLaptop() throws {
    var rig = try DropRig()
    let report = try rig.commit(c1, to: rig.one, .before(a2))
    #expect(report.concealed.isEmpty)
    #expect(rig.windows(rig.one) == [a1, c1, a2] && rig.windows(rig.three) == [])
    #expect([a1, c1, a2].allSatisfy { rig.shows($0, on: 0) })
    #expect(rig.session.model.focusedSpace == rig.one && rig.session.model.focusTarget == a1)
    #expect(rig.desktop.activated.isEmpty)
  }

  @Test func aHiddenWindowDroppedOnAShownSpaceIsRevealedThere() throws {
    var rig = try DropRig()
    let report = try rig.commit(b1, to: rig.three, .append)
    #expect(report.revealed == [b1] && report.concealed.isEmpty)
    #expect(rig.windows(rig.two) == [b2] && rig.windows(rig.three) == [c1, b1])
    #expect(rig.shows(b1, on: 1) && rig.isParked(b2))
    #expect(rig.desktop.activated.isEmpty && rig.session.model.focusTarget == a1)
    let saved = try rig.desktop.store.load()
    #expect(saved.hidden.map(\.window.id) == [b2])
  }

  @Test func theDroppedWindowHonorsItsMinimumSize() throws {
    var rig = try DropRig()
    let minimums = [a2: CGSize(width: 700, height: 300)]
    let miniature = try #require(
      rig.session.miniature(
        dragging: a2, to: rig.three, desktop: rig.desktop, minimums: minimums))
    let drop = try #require(miniature.drop(.append, name: rig.tracker.name(of:)))
    _ = try rig.session.drop(
      drop, tracker: rig.tracker, desktop: rig.desktop, minimums: minimums
    ).get()
    let frame = try #require(rig.frame(a2))
    #expect(frame.width >= 700 && frame.height >= 300)
    #expect(rig.shows(a2, on: 1))
  }

  @Test func anExchangePreservesBothSplitsAndUnrelatedFloatOwnership() throws {
    var rig = try DropRig()
    let laptop = LayoutKey(space: rig.one, role: .builtIn)
    let monitor = LayoutKey(space: rig.three, role: .external(1))
    rig.session.layoutStates[laptop] = SpaceLayoutState(primaryRatio: 0.62)
    rig.session.layoutStates[monitor] = SpaceLayoutState(primaryRatio: 0.39)
    rig.session.model.setFloating(a2, true)
    let oldFrame = rig.frame(a2)
    let setup = rig.session.setup
    _ = try rig.commit(a1, to: rig.three, .exchange(c1))
    #expect(rig.session.setup == setup)
    #expect(rig.session.layoutStates[laptop]?.primaryRatio == 0.62)
    #expect(rig.session.layoutStates[monitor]?.primaryRatio == 0.39)
    #expect(rig.session.model.space(rig.one)?.floating == [a2] && rig.frame(a2) == oldFrame)
    #expect(rig.session.model.focusTarget == c1 && rig.desktop.activated == [c1])
    let saved = try rig.desktop.store.load()
    #expect(saved.spaces.map { $0.windows.map(\.id) } == [[c1, a2], [b1, b2], [a1]])
    #expect(saved.spaces.first?.floating.map(\.id) == [a2])
  }

  @Test func anExchangeKeepsTrackGroupsInShownAndHiddenSlots() throws {
    var rig = try DropRig()
    let laptop = LayoutKey(space: rig.one, role: .builtIn)
    let hiddenKey = LayoutKey(space: rig.two, role: .builtIn)
    func grouped(_ members: [WindowID]) -> SpaceLayoutState {
      var state = SpaceLayoutState(layout: .track)
      let input = LayoutInput(
        bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), windows: members)
      let change = TrackLayout.group(
        state.trackSizing, input, window: members[1], toward: .previous)
      state.setTrackSizing(change.sizing)
      return state
    }
    rig.session.layoutStates[laptop] = grouped([a1, a2])
    rig.session.layoutStates[hiddenKey] = grouped([b1, b2])
    _ = try rig.commit(a1, to: rig.two, .exchange(b1))
    #expect(rig.windows(rig.one) == [b1, a2] && rig.windows(rig.two) == [a1, b2])
    #expect(rig.session.layoutStates[laptop]?.trackSizing.groups([b1, a2]) == [[b1, a2]])
    #expect(rig.session.layoutStates[hiddenKey]?.trackSizing.groups([a1, b2]) == [[a1, b2]])
  }

  // MARK: Floats

  @Test func aFloatingWindowOnlyAppends() throws {
    var rig = try DropRig()
    rig.session.model.setFloating(a2, true)
    let miniature = try #require(
      rig.session.miniature(dragging: a2, to: rig.two, desktop: rig.desktop))
    for target in [SpaceMiniature.Target.before(b1), .after(b1), .exchange(b1)] {
      #expect(miniature.drop(target, name: rig.tracker.name(of:)) == nil, "\(target)")
    }
    _ = try rig.commit(a2, to: rig.two, .append)
    #expect(rig.windows(rig.two) == [b1, b2, a2])
    #expect(rig.session.model.space(rig.two)?.floating == [a2])
  }

  @Test func aFloatingAnchorIsNotATarget() throws {
    var rig = try DropRig()
    rig.session.model.setFloating(b1, true)
    let miniature = try #require(
      rig.session.miniature(dragging: a2, to: rig.two, desktop: rig.desktop))
    for target in [SpaceMiniature.Target.before(b1), .after(b1), .exchange(b1)] {
      #expect(miniature.drop(target, name: rig.tracker.name(of:)) == nil, "\(target)")
    }
    #expect(miniature.drop(.before(b2), name: rig.tracker.name(of:)) != nil)
  }

  // MARK: Visibility and ownership

  @Test func aWindowTheUserHidAndAHiddenAppAreNotTargets() throws {
    var rig = try DropRig()
    rig.desktop.client.minimized = [b2]
    var miniature = try #require(
      rig.session.miniature(dragging: a2, to: rig.two, desktop: rig.desktop))
    #expect(miniature.drop(.before(b2), name: rig.tracker.name(of:)) == nil)
    #expect(miniature.drop(.before(b1), name: rig.tracker.name(of:)) != nil)

    rig.desktop.hiddenApps = [b1.pid]
    miniature = try #require(
      rig.session.miniature(dragging: a2, to: rig.two, desktop: rig.desktop))
    #expect(miniature.drop(.before(b1), name: rig.tracker.name(of:)) == nil)
    let report = try rig.commit(a2, to: rig.two, .append)
    #expect(report.concealed == [a2] && rig.windows(rig.two) == [b1, b2, a2])
  }

  @Test func theDropKeepsTheSameAppNicknameAndIdentity() throws {
    var rig = try DropRig()
    let name = try #require(rig.tracker.name(of: a2))
    rig.tracker.rename(name, to: "Draft")
    let drop = try rig.drop(a2, to: rig.two, .before(b1))
    _ = try rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop).get()
    #expect(rig.tracker.name(of: a2)?.nickname == "Draft")
    #expect(rig.frame(a1) != nil && !rig.isParked(a1) && rig.windows(rig.one) == [a1])
    #expect(rig.session.model.spaceID(containing: a2) == rig.two)
  }

  // MARK: Self drops

  @Test func aWindowCannotDropOnItsOwnSpaceOrOnItself() throws {
    let rig = try DropRig()
    #expect(rig.session.miniature(dragging: a1, to: rig.one, desktop: rig.desktop) == nil)
    #expect(rig.session.miniature(dragging: b1, to: rig.two, desktop: rig.desktop) == nil)
    let miniature = try #require(
      rig.session.miniature(dragging: a1, to: rig.two, desktop: rig.desktop))
    for target in [SpaceMiniature.Target.before(a1), .after(a1), .exchange(a1)] {
      #expect(miniature.drop(target, name: rig.tracker.name(of:)) == nil, "\(target)")
    }
  }

  // MARK: Staleness

  enum Stale: CaseIterable, Sendable {
    case anchorMoved, anchorOrder, anchorFloated, sourceMoved, sourceOrder, sourceFloated
    case sourceClosed, destinationOrder, destinationRemoved

    func apply(_ rig: inout DropRig) {
      switch self {
      case .anchorMoved: _ = rig.session.model.move(b1, to: rig.three)
      case .anchorOrder: _ = rig.session.model.swap(b1, b2)
      case .anchorFloated: _ = rig.session.model.setFloating(b1, true)
      case .sourceMoved: _ = rig.session.model.move(a2, to: rig.three)
      case .sourceOrder: _ = rig.session.model.swap(a1, a2)
      case .sourceFloated: _ = rig.session.model.setFloating(a2, true)
      case .sourceClosed: _ = rig.session.model.remove(a2)
      case .destinationOrder: _ = rig.session.model.move(c1, to: rig.two, at: 0)
      case .destinationRemoved: _ = rig.session.model.removeSpace(rig.two, into: rig.three)
      }
    }
  }

  @Test func aFreshDropBeginsWithoutChangingTheModel() throws {
    var rig = try DropRig()
    let drop = try rig.drop(a2, to: rig.two, .before(b1))
    let before = rig.session.model
    let (step, rollback) = WindowActions.begin(
      .drop(drop), model: &rig.session.model, setup: rig.session.setup, context: .init())
    #expect(step == .drop(drop))
    #expect(rig.session.model == before && rollback.model == before)
  }

  @Test(arguments: Stale.allCases)
  func aDropWhoseOrdersChangedIsStale(change: Stale) throws {
    var rig = try DropRig()
    let drop = try rig.drop(a2, to: rig.two, .before(b1))
    change.apply(&rig)
    let before = rig.session.model
    let moves = rig.desktop.client.moved
    let (step, _) = WindowActions.begin(
      .drop(drop), model: &rig.session.model, setup: rig.session.setup, context: .init())
    #expect(step == .none && rig.session.model == before)
    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    #expect((try? result.get()) == nil)
    #expect(rig.session.model == before && rig.desktop.client.moved == moves)
    #expect(rig.desktop.activated.isEmpty)
  }

  @Test func aReplacedOrClosedWindowMakesTheDropStale() throws {
    for closed in [false, true] {
      var rig = try DropRig()
      let drop = try rig.drop(a2, to: rig.two, .append)
      let before = rig.session.model
      let moves = rig.desktop.client.moved
      if closed {
        rig.tracker.reconcile(
          pid: a2.pid, listed: [a1], alive: [a1, b1, b2, c1], afterPause: true)
      } else {
        // The same number now belongs to a different window: the old drop must not move it.
        rig.tracker.reconcile(
          pid: a2.pid, listed: [a1, a2], alive: Set(everyone), replaced: [a2])
      }
      let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
      #expect((try? result.get()) == nil, "closed: \(closed)")
      #expect(rig.session.model == before && rig.desktop.client.moved == moves)
    }
  }

  @Test func aTargetThatIsNoLongerEligibleOrLaidOutTheSameIsRefused() throws {
    var rig = try DropRig()
    let before = rig.session.model
    let moves = rig.desktop.client.moved

    let drop = try rig.drop(a2, to: rig.two, .before(b2))
    rig.desktop.client.minimized = [b2]
    var result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    #expect((try? result.get()) == nil)
    rig.desktop.client.minimized = []

    // The destination switched to Floating after the drag began: before/after no longer exist.
    let resolved = try #require(rig.session.setup.current?.resolution.spaces[rig.two])
    var working = WorkingLayouts()
    working.set(.floating, for: rig.two, resolved: resolved)
    result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop, working: working)
    #expect((try? result.get()) == nil)
    #expect(rig.session.model == before && rig.desktop.client.moved == moves)
    #expect(rig.desktop.activated.isEmpty)
  }

  // MARK: Stack groups

  /// b1 and b2 form a stack on Two (b2 shown); a1 and a2 optionally one on One.
  private func grouped(source: Bool = false) throws -> DropRig {
    var rig = try DropRig()
    rig.session.model.group(b2, with: b1)
    if source {
      rig.session.model.group(a2, with: a1)
      _ = try rig.session.showShown(desktop: rig.desktop).get()
    }
    return rig
  }

  @Test(arguments: [
    (SpaceMiniature.Target.before(b2), [a2, b1, b2]),
    (.after(b2), [b1, b2, a2]),
    (.append, [b1, b2, a2]),
  ])
  func insertingAroundAGroupNeverSplitsOrJoinsIt(
    target: SpaceMiniature.Target, order: [WindowID]
  ) throws {
    var rig = try grouped()
    let before = rig.session.model
    let miniature = try #require(
      rig.session.miniature(dragging: a2, to: rig.two, desktop: rig.desktop))
    let projection = try #require(miniature.project(target))
    #expect(projection.destination.windows == order)
    #expect(projection.destination.stackGroups == before.space(rig.two)?.stackGroups)
    #expect(rig.session.model == before)

    _ = try rig.commit(a2, to: rig.two, target)
    #expect(rig.windows(rig.two) == order)
    #expect(rig.session.model.space(rig.two)?.stackGroups == before.space(rig.two)?.stackGroups)
    #expect(rig.session.model.space(rig.two)?.stackGroup(containing: a2) == nil)
  }

  @Test func aHiddenMemberIsNotATarget() throws {
    let rig = try grouped()
    let miniature = try #require(
      rig.session.miniature(dragging: a2, to: rig.two, desktop: rig.desktop))
    for target in [SpaceMiniature.Target.before(b1), .after(b1), .exchange(b1)] {
      #expect(miniature.project(target) == nil, "\(target)")
      #expect(miniature.drop(target, name: rig.tracker.name(of:)) == nil, "\(target)")
    }
  }

  @Test(arguments: [(b2, [b1, a2]), (b1, [a2, b2])])
  func exchangingWithTheVisibleMemberReplacesItBesideTheSurvivors(
    shown: WindowID, order: [WindowID]
  ) throws {
    var rig = try grouped()
    rig.session.model.selectInGroup(shown)
    let hidden = shown == b1 ? b2 : b1
    let miniature = try #require(
      rig.session.miniature(dragging: a2, to: rig.two, desktop: rig.desktop))
    let projection = try #require(miniature.project(.exchange(shown)))
    #expect(projection.destination.windows == order && projection.source.windows == [a1, shown])

    _ = try rig.commit(a2, to: rig.two, .exchange(shown))
    #expect(rig.windows(rig.two) == order && rig.windows(rig.one) == [a1, shown])
    // The incoming window never joins the survivor, which was a pair and is now alone.
    #expect(rig.session.model.space(rig.two)?.stackGroups.isEmpty == true)
    #expect(rig.windows(rig.two)?.contains(hidden) == true)
  }

  @Test func aGroupedDragOnlyDetachesTheMovedMember() throws {
    var rig = try grouped(source: true)
    let miniature = try #require(
      rig.session.miniature(dragging: a2, to: rig.two, desktop: rig.desktop))
    let projection = try #require(miniature.project(.before(b2)))
    #expect(projection.source.windows == [a1] && projection.source.stackGroups.isEmpty)
    #expect(projection.destination.windows == [a2, b1, b2])

    _ = try rig.commit(a2, to: rig.two, .before(b2))
    #expect(rig.windows(rig.one) == [a1] && rig.windows(rig.two) == [a2, b1, b2])
    #expect(rig.session.model.space(rig.one)?.stackGroups.isEmpty == true)
    #expect(rig.session.model.space(rig.two)?.stackGroups.map(\.members) == [[b1, b2]])
  }

  @Test func exchangingFromAGroupPutsTheOtherWindowAfterTheSurvivors() throws {
    var rig = try grouped(source: true)
    let miniature = try #require(
      rig.session.miniature(dragging: a1, to: rig.three, desktop: rig.desktop))
    let projection = try #require(miniature.project(.exchange(c1)))
    #expect(projection.source.windows == [a2, c1] && projection.destination.windows == [a1])
    #expect(projection.source.stackGroups.isEmpty && projection.destination.stackGroups.isEmpty)

    _ = try rig.commit(a1, to: rig.three, .exchange(c1))
    #expect(rig.windows(rig.one) == [a2, c1] && rig.windows(rig.three) == [a1])
    #expect(rig.session.model.space(rig.one)?.stackGroups.isEmpty == true)
  }

  @Test func changingAGroupAfterHoverMakesTheDropStale() throws {
    var rig = try grouped()
    let drop = try rig.drop(a2, to: rig.two, .before(b2))
    rig.session.model.ungroup(containing: b1)
    let before = rig.session.model
    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    #expect((try? result.get()) == nil)
    #expect(rig.session.model == before)
  }
}
