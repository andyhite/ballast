import BallastCore
import CoreGraphics
import Foundation
import Testing

// A drop is one switch: every refusal leaves the model, the displays, the windows and the file
// as they were, except windows a refused rollback strands, which stay recoverable.

private let a1 = WindowID(pid: 10, number: 1)
private let a2 = WindowID(pid: 10, number: 2)
private let b1 = WindowID(pid: 20, number: 1)
private let b2 = WindowID(pid: 20, number: 2)
private let c1 = WindowID(pid: 30, number: 1)

@Suite struct SpaceDropFailureTests {
  private let fixture = SpaceTransitionTests()

  /// The model, displays and saved membership are as before; nothing was activated.
  private func expectUnchanged(_ rig: DropRig, _ before: SpaceSession) throws {
    #expect(rig.session.model == before.model)
    #expect(rig.session.setup == before.setup)
    #expect(rig.desktop.activated.isEmpty)
    #expect(rig.desktop.released.isEmpty)
    let saved = try rig.desktop.store.load()
    #expect(
      saved.spaces.map { $0.windows.map(\.id) } == before.model.spaces.map(\.windows))
  }

  @Test(arguments: [false, true], [false, true])
  func refusedSendActivationRestoresBothSpaces(shown: Bool, follow: Bool) throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let target = shown ? rig.three : rig.two
    let (_, rollback) = fixture.begin(.send(to: target, follow: follow), &rig.session)
    rig.desktop.refusesFocus = true
    let result = rig.session.send(
      a1, from: rig.one, to: target, follow: follow, rollback: rollback, desktop: rig.desktop)
    guard case .failure(.failed(let failure)) = result.sent else {
      Issue.record("Expected refused activation, got \(result.sent)")
      return
    }
    #expect(failure.step == .focus && failure.window == (follow ? a1 : a2))
    #expect(failure.stranded.isEmpty && result.followed == nil)
    try expectUnchanged(rig, before)
    #expect(rig.desktop.client.frames == frames)
    #expect(rig.session.concealer.concealed == before.concealer.concealed)
    #expect(rig.session.placedFrames == before.placedFrames)
    let saved = try rig.desktop.store.load()
    #expect(saved.shown == rig.one.rawValue && Set(saved.hidden.map(\.window.id)) == [b1, b2])
  }

  @Test(arguments: [false, true], [false, true])
  func failedFinalSendWriteUndoesTheMove(shown: Bool, follow: Bool) throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let target = shown ? rig.three : rig.two
    let (_, rollback) = fixture.begin(.send(to: target, follow: follow), &rig.session)
    rig.desktop.failSaveAt = rig.desktop.written.count + 1
    let result = rig.session.send(
      a1, from: rig.one, to: target, follow: follow, rollback: rollback, desktop: rig.desktop)
    #expect(result.sent == .failure(.notSaved(stranded: [])) && result.followed == nil)
    try expectUnchanged(rig, before)
    #expect(rig.desktop.client.frames == frames)
    #expect(rig.session.concealer.concealed == before.concealer.concealed)
    #expect(rig.session.placedFrames == before.placedFrames)
  }

  @Test(arguments: [false, true])
  func losingHideEligibilityDuringAMoveIsNotASaveFailure(send: Bool) throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let drop = try rig.drop(a1, to: rig.two, .append)
    var checked = false
    rig.desktop.placement = { id in
      guard id == a1 else { return .success(true) }
      defer { checked = true }
      return .success(!checked)
    }
    let result: TransitionResult
    if send {
      let (_, rollback) = fixture.begin(.send(to: rig.two, follow: false), &rig.session)
      result =
        rig.session.send(
          a1, from: rig.one, to: rig.two, follow: false, rollback: rollback, desktop: rig.desktop
        ).sent
    } else {
      result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    }
    #expect(result == .failure(.incompleteHide(stranded: [])))
    try expectUnchanged(rig, before)
    #expect(rig.desktop.client.frames == frames && rig.desktop.client.moved.contains(a2))
  }

  @Test(arguments: [false, true])
  func sendingPastACarriedParkDoesNotCountItAsANewHide(follow: Bool) throws {
    var (session, desk) = try fixture.start()
    let sibling = WindowID(pid: 40, number: 1)
    desk.client.frames[sibling] = desk.client.frames[a2]
    session.model.adopt(sibling, into: fixture.one)
    session.model.group(a1, with: a2)
    session.model.group(sibling, with: a2)
    session.model.focus(a1)
    _ = try session.showShown(desktop: desk).get()
    let saved = try desk.store.load()
    let original = try #require(saved.hidden.first { $0.window.id == a2 })
    var recovery = Recovery(saved)
    var model = SpaceModel(configuration: fixture.config)
    for id in session.model.spaces.flatMap(\.windows) {
      try #require(recovery.place(id, key: desk.key(id)!, in: &model))
    }
    model.focus(a1)
    let setup = session.setup
    session = SpaceSession(model: model)
    session.setup = setup
    desk.client.unreadable = [a2]
    #expect(session.retryRecovery(&recovery, now: 0, settling: false, desktop: desk))
    desk.carried = recovery
    try #require(recovery.leftover.hidden == [original])
    let writes = desk.written.count
    let (_, rollback) = fixture.begin(.send(to: fixture.two, follow: follow), &session)
    let result = session.send(
      a1, from: fixture.one, to: fixture.two, follow: follow, rollback: rollback, desktop: desk)
    _ = try result.sent.get()
    #expect(session.isShown(fixture.two) == follow)
    #expect(session.model.spaceID(containing: a1) == fixture.two)
    #expect(desk.client.frames[a2] == original.parked && session.concealer.concealed[a2] == nil)
    for state in desk.written.dropFirst(writes) {
      #expect(state.hidden.filter { $0.window == original.window } == [original])
    }
  }

  @Test(arguments: [true, false])
  func aFailedRevealAfterTheDraggedWindowHidesRollsBack(restores: Bool) throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let drop = try rig.drop(a1, to: fixture.two, .exchange(b1))
    rig.desktop.client.writes[b1] = 0
    if !restores { rig.desktop.client.writes[a1] = 1 }  // hides, then refuses to come back

    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.window == b1 && failure.step == .reveal)
    #expect(failure.stranded == (restores ? [] : [a1]))
    #expect(rig.desktop.client.moved.contains(a1))
    try expectUnchanged(rig, before)
    #expect(rig.session.stranded(desktop: rig.desktop) == failure.stranded)
    let saved = try rig.desktop.store.load()
    #expect(Set(saved.hidden.map(\.window.id)) == (restores ? [b1, b2] : [a1, b1, b2]))
    if restores {
      #expect(rig.desktop.client.frames == frames)
    } else {
      let parked = try #require(rig.desktop.client.frames[a1])
      #expect(Concealer.exposure(parked, on: rig.desktop.screens) == 0)
      #expect(saved.hidden.first { $0.window.id == a1 }?.restore == frames[a1])
    }

    // Restart: the file still places every window in its old Space.
    var next = SpaceModel(configuration: fixture.config)
    var recovery = Recovery(saved)
    if let space = recovery.shown { next.focusSpace(space) }
    for id in frames.keys {
      #expect(recovery.place(id, key: rig.desktop.key(id)!, in: &next))
    }
    #expect(next.spaces.map(\.windows) == before.model.spaces.map(\.windows))

    if !restores {  // a later pass brings the stranded window back
      rig.desktop.client.writes = [:]
      #expect((try? rig.session.showShown(desktop: rig.desktop).get())?.revealed == [a1])
      #expect(rig.session.stranded(desktop: rig.desktop) == [])
    }
  }

  @Test func aDropToAHiddenSpaceRetriesAnUncertainHide() throws {
    var rig = try DropRig()
    let desk = rig.desktop
    try fixture.leaveA1Uncertain(&rig.session, desk)
    fixture.heal(desk)
    let drop = try rig.drop(a1, to: rig.two, .append)
    let before = rig.session
    desk.client.ignoresMoves = [a1]
    desk.client.blindAfterMove = [a1]
    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: desk)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("committed a drop without parking the window")
      return
    }
    #expect(failure.stranded == [a1])
    try expectUnchanged(rig, before)
    fixture.expectUncertainA1(rig.session, desk)
    fixture.heal(desk)
    let report = try rig.session.drop(drop, tracker: rig.tracker, desktop: desk).get()
    #expect(report.concealed == [a1] && rig.isParked(a1))
    try fixture.expectRevealAfterReload(a1, desk)
  }

  @Test func aRefusedVisibleSwapRestoresTheEarlierRelocation() throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let drop = try rig.drop(a1, to: fixture.three, .exchange(c1))
    rig.desktop.client.writes[c1] = 0

    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.window == c1 && failure.stranded == [])
    #expect(rig.desktop.client.moved.contains(a1))
    #expect(rig.desktop.client.frames == frames)
    #expect(rig.session.placedFrames == before.placedFrames)
    try expectUnchanged(rig, before)
  }

  @Test func anOffscreenReadbackOnTheNearestDisplayUndoesBothMoves() throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let drop = try rig.drop(a1, to: rig.three, .exchange(c1))
    let offscreen = CGRect(x: -1000, y: 799, width: 500, height: 700)
    rig.desktop.client.redirectNext[c1] = offscreen

    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.error == .notRestored(offscreen) && failure.stranded.isEmpty)
    #expect(rig.desktop.client.moved.contains(a1))
    #expect(rig.desktop.client.frames == frames)
    #expect(rig.session.concealer.concealed == before.concealer.concealed)
    try expectUnchanged(rig, before)
  }

  @Test(arguments: [false, true])
  func aStrandedRelocationCanBeRecoveredAfterRestart(refuseRollbackSave: Bool) throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let drop = try rig.drop(a1, to: rig.three, .exchange(c1))
    rig.desktop.client.redirectNext[c1] = CGRect(x: 2000, y: 799, width: 500, height: 700)
    rig.desktop.client.writes[c1] = 1
    if refuseRollbackSave { rig.desktop.failSaveAt = rig.desktop.written.count + 1 }

    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.stranded == [c1] && rig.isParked(c1))
    #expect(rig.frame(a1) == frames[a1])
    #expect(rig.session.stranded(desktop: rig.desktop) == [c1])
    try expectUnchanged(rig, before)

    let saved = try rig.desktop.store.load()
    let record = try #require(saved.hidden.first { $0.window.id == c1 })
    #expect(record.restore == frames[c1])
    var restarted = Concealer()
    let client = rig.desktop.client
    client.writes = [:]
    let adopted = try restarted.adopt(record, screens: rig.desktop.screens, client: client).get()
    #expect(adopted)
    try restarted.reveal(c1, screens: rig.desktop.screens, client: client).get()
    #expect(client.frames == frames)
  }

  @Test func aVisibleRelocationCanLandAtItsScrollingStrip() throws {
    var rig = try DropRig()
    let frame = try #require(rig.frame(c1))
    let strip = CGRect(x: -480, y: 8, width: 500, height: 784)
    let report = rig.session.switchWindows(
      hiding: [], showing: [], targets: [c1: strip], relocating: [WindowFrame(c1, frame)],
      desktop: rig.desktop)
    #expect(report == SwitchReport())
    #expect(rig.frame(c1) == strip)
  }

  @Test(arguments: [true, false])
  func refusedPreparationMovesNothingAndKeepsTheFile(failsSave: Bool) throws {
    var rig = try DropRig()
    let before = rig.session
    let moved = rig.desktop.client.moved
    let drop = try rig.drop(a1, to: fixture.two, .exchange(b1))
    rig.desktop.failSaves = failsSave
    rig.desktop.displaysChange = !failsSave

    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    #expect(result == .failure(.notPrepared))
    #expect(rig.desktop.client.moved == moved)
    try expectUnchanged(rig, before)
  }

  @Test func aRevealClampedToTheWrongDisplayParksAgainBeforeRollback() throws {
    var rig = try DropRig()
    let before = rig.session
    let original = rig.desktop.client.frames[c1]
    let drop = try rig.drop(c1, to: fixture.two, .exchange(b1))
    rig.desktop.client.redirectNext[b1] = rig.desktop.client.frames[a1]
    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.window == b1 && failure.stranded.isEmpty)
    #expect(rig.desktop.client.frames[c1] == original)
    #expect(rig.isParked(b1))
    let saved = try rig.desktop.store.load()
    let restore = saved.hidden.first { $0.window.id == b1 }?.restore
    #expect(restore == before.concealer.concealed[b1]?.restore)
    try expectUnchanged(rig, before)
  }

  @Test func aFailedFinalWriteLeavesThePendingRecordUsableOnRestart() throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let drop = try rig.drop(a1, to: fixture.two, .exchange(b1))
    rig.desktop.failSaveAt = rig.desktop.written.count + 1
    rig.desktop.client.writes[a1] = 1
    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    #expect(result == .failure(.notSaved(stranded: [a1])))
    try expectUnchanged(rig, before)
    #expect(rig.session.placedFrames == before.placedFrames)
    let pending = try rig.desktop.store.load()
    // The visible neighbor also moved during reflow, but rollback put it back.
    #expect(Set(pending.hidden.map(\.window.id)) == [a1, a2, b1, b2])
    #expect(rig.frame(a2) == frames[a2])
    var restarted = Concealer()
    for record in pending.hidden {
      let hidden = try restarted.adopt(
        record, screens: rig.desktop.screens, client: rig.desktop.client
      ).get()
      #expect(hidden == (record.window.id != a2))
    }
    rig.desktop.client.writes = [:]
    try restarted.reveal(a1, screens: rig.desktop.screens, client: rig.desktop.client).get()
    #expect(rig.desktop.client.frames[a1] == frames[a1])
    #expect(restarted.concealed[b1]?.restore == before.concealer.concealed[b1]?.restore)
  }

  @Test(arguments: [false, true])
  func aParkedBystanderKeepsItsSlotAcrossAKeyGap(beforeHover: Bool) throws {
    var rig = try DropRig()
    let before = try rig.desktop.store.load()
    let original = try #require(before.hidden.first { $0.window.id == b2 })
    if beforeHover { rig.desktop.unnameable = [b2] }
    let drop = try rig.drop(a1, to: fixture.two, .exchange(b1))
    rig.desktop.unnameable = [b2]
    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    _ = try result.get()
    let saved = try rig.desktop.store.load()
    #expect(saved.hidden.filter { $0.window.id == b2 } == [original])
    #expect(saved.spaces.map { $0.windows.map(\.id) } == rig.session.model.spaces.map(\.windows))
    #expect(rig.isParked(b2) && rig.isParked(a1))
    #expect(rig.windows(rig.one) == [b1, a2] && rig.windows(rig.two) == [a1, b2])
    #expect(rig.desktop.missingKeys.contains(b2))
  }

  @Test(arguments: [a1, b1])
  func losingAParticipantsKeyAfterHoverNamesItAndRefusesTheExchange(window: WindowID) throws {
    var rig = try DropRig()
    let before = rig.session
    let moved = rig.desktop.client.moved
    let saved = try rig.desktop.store.load()
    let drop = try rig.drop(a1, to: fixture.two, .exchange(b1))
    rig.desktop.unnameable = [window]
    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    #expect(result == .failure(.notPrepared))
    #expect(rig.desktop.missingKeys.first == window)
    #expect(rig.desktop.client.moved == moved)
    #expect(try rig.desktop.store.load().hidden == saved.hidden)
    try expectUnchanged(rig, before)
  }

  @Test func aSavedKeyCannotKeepAnAbsentBystanderInThePreview() throws {
    var rig = try DropRig()
    let before = rig.session
    let moved = rig.desktop.client.moved
    let drop = try rig.drop(a1, to: fixture.two, .exchange(b1))
    rig.desktop.unnameable = [b2]
    rig.desktop.placement = { $0 == b2 ? .failure(.rejected) : .success(true) }
    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    #expect(result == .failure(.notPrepared))
    #expect(rig.desktop.missingKeys.first == b2)
    #expect(rig.desktop.client.moved == moved)
    try expectUnchanged(rig, before)
  }

  enum Fault: CaseIterable {
    case unreadableDragged, unreadableAnchor, minimizedDragged, minimizedAnchor, unconcealable
  }

  @Test(arguments: Fault.allCases)
  func anUnreadableMinimizedOrUnconcealableParticipantRefusesTheDrop(fault: Fault) throws {
    var rig = try DropRig()
    let before = rig.session
    let frames = rig.desktop.client.frames
    let drop = try rig.drop(a1, to: fixture.two, .exchange(b1))
    switch fault {
    case .unreadableDragged: rig.desktop.client.unreadable = [a1]
    case .unreadableAnchor: rig.desktop.client.unreadable = [b1]
    case .minimizedDragged: rig.desktop.client.minimized = [a1]
    case .minimizedAnchor: rig.desktop.client.minimized = [b1]
    case .unconcealable: rig.desktop.unconcealable = [a1]
    }

    let result = rig.session.drop(drop, tracker: rig.tracker, desktop: rig.desktop)
    #expect(throws: TransitionRefusal.self) { try result.get() }
    #expect(rig.desktop.client.frames == frames)
    try expectUnchanged(rig, before)
  }
}
