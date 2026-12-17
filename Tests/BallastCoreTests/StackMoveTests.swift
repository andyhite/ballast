import BallastCore
import CoreGraphics
import Testing

private let first = WindowID(pid: 10, number: 1)
private let active = WindowID(pid: 10, number: 2)
private let last = WindowID(pid: 10, number: 3)
private let neighbor = WindowID(pid: 40, number: 1)
private let monitor = WindowID(pid: 30, number: 1)
private let hidden = WindowID(pid: 20, number: 1)

extension DropRig {
  fileprivate mutating func stack() throws {
    for id in [last, neighbor] {
      desktop.client.frames[id] = frame(first)
      session.model.adopt(id, into: one)
    }
    session.model.group(active, with: first)
    session.model.group(last, with: first)
    session.model.focus(active)
    _ = try session.showShown(desktop: desktop).get()
    try #require(isParked(first) && isParked(last))
  }

  fileprivate mutating func perform(_ action: WindowAction) throws -> TransitionResult {
    let context = ActionContext(
      frames: session.placedFrames[one] ?? [],
      displays: [one: desktop.screens[0].frame, three: desktop.screens[1].frame])
    let (step, rollback) = session.beginAction(action, context: context, desktop: desktop)
    switch step {
    case .send(let window, let from, _, let to, let follow):
      let result = session.send(
        window, from: from, to: to, follow: follow, rollback: rollback, desktop: desktop)
      if follow, case .success = result.sent { return try #require(result.followed) }
      return result.sent
    case .arrange:
      let result = session.arrangeDetached(rollback: rollback, desktop: desktop)
      return try #require(result)
    default:
      Issue.record("Unexpected step: \(step)")
      return .failure(.notPrepared)
    }
  }

  fileprivate func checkJournal() throws {
    let state = try desktop.store.load()
    #expect(state.spaces.map { $0.windows.map(\.id) } == session.model.spaces.map(\.windows))
    #expect(Set(state.hidden.map(\.window.id)) == Set(session.concealer.concealed.keys))
    for id in session.concealer.concealed.keys { #expect(isParked(id)) }
    #expect(session.stranded(desktop: desktop).isEmpty)
  }
}

@Suite struct StackMoveTests {
  @Test func creatingAndRemovingTheFirstStackCommitsVisibilityOrRollsBack() throws {
    var rig = try DropRig()
    let before = rig.session.model
    let frames = rig.desktop.client.frames
    let action = WindowAction.groupWindow(active, with: first)
    rig.desktop.client.minimized.insert(first)
    let excluded = try rig.perform(action)
    #expect(excluded == .failure(.notPrepared))
    #expect(rig.session.model == before && rig.desktop.client.frames == frames)
    rig.desktop.client.minimized.remove(first)
    rig.desktop.refusesFocus = true
    let refused = try rig.perform(action)
    #expect(throws: TransitionRefusal.self) { try refused.get() }
    #expect(rig.session.model == before && rig.desktop.client.frames == frames)
    rig.desktop.refusesFocus = false
    _ = try rig.perform(action).get()
    #expect(rig.session.model.focusTarget == active && rig.desktop.activated.last == active)
    #expect(rig.isParked(first) && rig.shows(active, on: 0))
    #expect(rig.windows(rig.one) == [first, active])
    try rig.checkJournal()
    _ = try rig.perform(.ungroup(nil)).get()
    #expect(rig.session.model.space(rig.one)?.stackGroups.isEmpty == true)
    #expect(rig.shows(first, on: 0) && rig.shows(active, on: 0))
    try rig.checkJournal()
  }

  @Test func movingOneInactiveMemberToAnotherTileLeavesItsSiblingsInPlace() throws {
    var rig = try DropRig()
    try rig.stack()
    _ = try rig.perform(.groupWindow(first, with: neighbor)).get()
    #expect(rig.windows(rig.one) == [active, last, neighbor, first])
    #expect(rig.session.model.focusTarget == first)
    #expect(rig.shows(active, on: 0) && rig.shows(first, on: 0))
    #expect(rig.isParked(last) && rig.isParked(neighbor))
    _ = try rig.perform(.detachWindow(neighbor)).get()
    #expect(rig.windows(rig.one) == [active, last, first, neighbor])
    #expect(rig.shows(neighbor, on: 0) && rig.isParked(last))
    try rig.checkJournal()
  }

  @Test(arguments: [false, true])
  func movingAnInactiveMemberOrItsEntireGroup(acrossDisplays: Bool) throws {
    for whole in [false, true] {
      var rig = try DropRig()
      try rig.stack()
      let to = acrossDisplays ? rig.three : rig.two
      let original = rig.session.model.space(rig.one)?.stackGroups
      let order = try #require(rig.windows(to))
      let action: WindowAction = whole ? .moveGroup(first, to: to) : .sendWindow(first, to: to)
      _ = try rig.perform(action).get()
      #expect(rig.windows(to) == order + (whole ? [first, active, last] : [first]))
      #expect(rig.windows(rig.one) == (whole ? [neighbor] : [active, last, neighbor]))
      let destination = try #require(rig.session.model.space(to))
      if whole {
        #expect(destination.stackGroups == original && destination.lastFocus == active)
        #expect(rig.isParked(first) && rig.isParked(last))
        #expect(rig.shows(active, on: 1) == acrossDisplays)
        #expect(rig.desktop.activated == [neighbor])
      } else {
        #expect(destination.stackGroups.isEmpty && destination.lastFocus == first)
        #expect(rig.session.model.space(rig.one)?.stackGroups.first?.members == [active, last])
        #expect(rig.shows(first, on: 1) == acrossDisplays)
        #expect(rig.shows(active, on: 0) && rig.isParked(last))
        #expect(rig.desktop.activated.isEmpty)
      }
      try rig.checkJournal()
    }
  }

  @Test(arguments: [false, true])
  func sendingTheSelectionRevealsTheNextSurvivorOrFollows(follow: Bool) throws {
    var rig = try DropRig()
    try rig.stack()
    _ = try rig.perform(.send(to: rig.two, follow: follow)).get()
    let source = try #require(rig.session.model.space(rig.one))
    #expect(source.stackGroups.first?.members == [first, last])
    #expect(source.stackGroups.first?.active == last)
    #expect(rig.session.model.focusTarget == (follow ? active : last))
    #expect(rig.desktop.activated == [follow ? active : last])
    #expect(rig.session.isShown(rig.two) == follow)
    #expect(rig.isParked(first) && rig.isParked(last) == follow && rig.isParked(active) != follow)
    try rig.checkJournal()
  }

  @Test func minimizedMemberBlocksWholeStackEditsButNotMovingAnotherMember() throws {
    var rig = try DropRig()
    try rig.stack()
    rig.desktop.client.minimized.insert(first)
    let before = rig.session.model
    for action in [
      WindowAction.groupWindow(neighbor, with: last), .ungroup(last),
      .moveGroup(last, to: rig.two), .moveFocusedGroup(to: rig.two),
    ] {
      let result = try rig.perform(action)
      #expect(throws: TransitionRefusal.self) { try result.get() }
      #expect(rig.session.model == before)
    }
    _ = try rig.perform(.sendWindow(active, to: rig.two)).get()
    #expect(rig.session.model.spaceID(containing: active) == rig.two)
    let survivors = try #require(rig.session.model.space(rig.one)?.stackGroups.first)
    #expect(survivors.members == [first, last] && survivors.active == last)
    #expect(rig.desktop.client.minimized == [first])
  }

  @Test func sendAndFollowLeavesAUserMinimizedNeighborAlone() throws {
    var rig = try DropRig()
    try rig.stack()
    let destination = try #require(rig.windows(rig.two))
    rig.desktop.client.minimized.insert(neighbor)
    _ = try rig.perform(.send(to: rig.two, follow: true)).get()
    #expect(rig.session.isShown(rig.two) && rig.session.model.focusTarget == active)
    #expect(rig.desktop.activated == [active])
    #expect(rig.windows(rig.two) == destination + [active])
    #expect(rig.windows(rig.one) == [first, last, neighbor])
    #expect(rig.session.model.space(rig.one)?.stackGroups.first?.members == [first, last])
    #expect(rig.desktop.client.minimized == [neighbor])
    #expect(rig.session.concealer.concealed[neighbor] == nil)
    try rig.checkJournal()
  }

  @Test func titleBarDisplaySendFollowsOnlyTheDraggedWindow() throws {
    var rig = try DropRig()
    try rig.stack()
    let origin = try #require(rig.frame(active))
    let drag = WindowDrag(
      window: active, start: origin, end: origin.offsetBy(dx: 1000, dy: 0),
      pointer: CGPoint(x: 1200, y: 90))
    let outcome = drag.resolve(
      space: rig.one, frames: [], floats: [], floating: false,
      displays: [
        (rig.one, rig.desktop.screens[0].frame), (rig.three, rig.desktop.screens[1].frame),
      ],
      spaceBar: [])
    guard case .run(let actions) = outcome else {
      Issue.record("No display send")
      return
    }
    #expect(actions == [.sendToDisplay(.right, follow: true)])
    _ = try rig.perform(try #require(actions.first)).get()
    #expect(rig.session.model.focusedSpace == rig.three && rig.shows(active, on: 1))
    #expect(rig.windows(rig.three) == [monitor, active])
    #expect(rig.shows(last, on: 0) && rig.isParked(first))
    try rig.checkJournal()
  }

  @Test(arguments: [
    WindowAction.toggleFloat, .reorder(active, to: 3), .swapMain, .exchange(neighbor),
  ])
  func sameSpaceCommitOrFailedReveal(action: WindowAction) throws {
    var rig = try DropRig()
    try rig.stack()
    if action == .swapMain { rig.session.model.reorder(neighbor, to: 0) }
    let before = rig.session.model
    let frames = rig.desktop.client.frames
    rig.desktop.client.writes[last] = 0
    let result = try rig.perform(action)
    #expect(throws: TransitionRefusal.self) { try result.get() }
    #expect(rig.session.model == before && rig.desktop.client.frames == frames)
    try rig.checkJournal()
    rig.desktop.client.writes = [:]
    _ = try rig.perform(action).get()
    let space = try #require(rig.session.model.space(rig.one))
    #expect(space.stackGroups.first?.members == [first, last])
    #expect(space.stackGroups.first?.active == last)
    #expect(space.floating.contains(active) == (action == .toggleFloat))
    #expect(rig.shows(last, on: 0) && rig.shows(active, on: 0) && rig.isParked(first))
    try rig.checkJournal()
  }

  enum Refusal: CaseIterable {
    case follow, unreadableNeighbor, restoredNeighbor, refusedHide, minimizedTransfer
    case group, focus, save, clamp, missingMember
  }

  @Test(arguments: Refusal.allCases)
  func aRejectedMoveRestoresMembershipFocusAndVisibility(fault: Refusal) throws {
    var rig = try DropRig()
    try rig.stack()
    let before = rig.session
    let frames = rig.desktop.client.frames
    var action = WindowAction.send(to: rig.two, follow: false)
    switch fault {
    case .follow:
      rig.desktop.client.writes[hidden] = 0
      action = .send(to: rig.two, follow: true)
    case .unreadableNeighbor:
      rig.desktop.client.minimizedRejected = [neighbor]
      action = .send(to: rig.two, follow: true)
    case .restoredNeighbor:
      rig.desktop.client.minimizedAnswers[neighbor] = [true, false]
      action = .send(to: rig.two, follow: true)
    case .refusedHide:
      rig.desktop.client.writes[neighbor] = 0
      action = .send(to: rig.two, follow: true)
    case .minimizedTransfer:
      rig.desktop.client.minimizedAnswers[active] = [false, true]
    case .group:
      rig.desktop.client.writes[active] = 0
      action = .moveGroup(last, to: rig.three)
    case .focus: rig.desktop.refusesFocus = true
    case .save: rig.desktop.failSaveAt = rig.desktop.written.count + 1
    case .clamp:
      rig.desktop.client.redirectNext[last] = CGRect(x: 1, y: 80, width: 200, height: 200)
    case .missingMember:
      rig.desktop.unnameable = [first]
      action = .moveGroup(active, to: rig.two)
    }
    let result = try rig.perform(action)
    #expect(throws: TransitionRefusal.self) { try result.get() }
    if fault == .minimizedTransfer { #expect(result == .failure(.incompleteHide(stranded: []))) }
    #expect(rig.session.model == before.model && rig.session.setup == before.setup)
    #expect(rig.session.placedFrames == before.placedFrames)
    #expect(rig.session.concealer.concealed == before.concealer.concealed)
    #expect(rig.desktop.client.frames == frames)
    if fault == .save {
      #expect(rig.desktop.activated.isEmpty)
      let pending = try rig.desktop.store.load()
      #expect(pending.spaces.map { $0.windows.map(\.id) } == before.model.spaces.map(\.windows))
    } else {
      try rig.checkJournal()
    }
  }

  @Test(arguments: [
    SpaceMiniature.Target.before(monitor), .after(monitor), .append, .exchange(monitor),
  ])
  func crowdedDropAgreesWithPreviewAcrossDisplays(target: SpaceMiniature.Target) throws {
    var rig = try DropRig()
    try rig.stack()
    let to = rig.three
    let others = (2...10).map { WindowID(pid: 30, number: $0) }
    for id in others {
      rig.session.model.adopt(id, into: to)
      rig.desktop.client.frames[id] = rig.frame(monitor)
    }
    rig.session.model.group(monitor, with: others[0])
    rig.session.model.group(others[1], with: monitor)
    rig.session.model.selectInGroup(monitor)
    _ = try rig.session.showShown(desktop: rig.desktop).get()
    let before = rig.session.model
    let writes = rig.desktop.client.moved
    let map = try #require(rig.session.miniature(dragging: active, to: to, desktop: rig.desktop))
    let projection = try #require(map.project(target))
    let drop = try #require(map.drop(target, name: rig.tracker.name(of:)))
    #expect(rig.session.model == before && rig.desktop.client.moved == writes)
    _ = try rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop).get()
    let committed = try #require(
      rig.session.miniature(dragging: neighbor, to: to, desktop: rig.desktop))
    #expect(committed.preview == projection.preview)
    #expect(rig.windows(to) == projection.destination.windows)
    #expect(rig.windows(rig.one) == projection.source.windows)
    #expect(rig.session.model.space(rig.one)?.stackGroups.first?.members == [first, last])
    let group = try #require(rig.session.model.space(to)?.stackGroups.first)
    if case .exchange = target {
      #expect(group.members == [others[0], others[1]] && group.active == others[1])
      #expect(rig.shows(monitor, on: 0) && rig.isParked(others[0]))
    } else {
      #expect(group.members == [others[0], monitor, others[1]] && group.active == monitor)
    }
    for tile in rig.session.placedFrames[to] ?? [] {
      #expect(rig.frame(tile.window) == tile.frame.integral)
    }
    try rig.checkJournal()
  }

  @Test func sameSpaceSendAndChangedProjectionAreNotMoves() throws {
    var rig = try DropRig()
    try rig.stack()
    let before = rig.session.model
    let one = rig.one
    let moved = rig.session.model.move(active, to: one)
    #expect(!moved && rig.session.model == before)
    let drop = try rig.drop(active, to: rig.three, .append)
    let result = rig.session.drop(
      drop, tracker: rig.tracker, desktop: rig.desktop,
      minimums: [active: CGSize(width: 710, height: 200)])
    #expect(result == .failure(.notPrepared))
    #expect(rig.session.model == before && rig.isParked(last) && rig.isParked(first))
    try rig.checkJournal()
  }
}
