import BallastCore
import CoreGraphics
import Foundation
import Testing

private let a1 = WindowID(pid: 10, number: 1)
private let b2 = WindowID(pid: 20, number: 2)
private let c1 = WindowID(pid: 30, number: 1)

@Suite struct SpaceSaveFailureTests {
  private let fixture = SpaceTransitionTests()

  enum Operation: CaseIterable { case sendToHidden, sendToShown, moveSpace }

  private func run(
    _ operation: Operation, _ session: inout SpaceSession, _ desktop: ScriptedDesktop
  ) -> TransitionResult {
    if operation == .moveSpace {
      return session.moveSpace(toDisplayOf: fixture.three, desktop: desktop)
    }
    let target = operation == .sendToHidden ? fixture.two : fixture.three
    let (_, rollback) = fixture.begin(.send(to: target, follow: false), &session)
    return session.send(
      a1, from: fixture.one, to: target, follow: false, rollback: rollback, desktop: desktop
    ).sent
  }

  @Test func repeatedSavesKeepTheLastDurableTabHostAndSaveOtherChanges() throws {
    var (session, desktop) = try fixture.start()
    let host = WindowID(pid: b2.pid, number: 42)
    desktop.recoveryHost = { $0 == b2 ? host : $0 }
    try #require(session.save(to: desktop))
    let original = try #require(try desktop.store.load().hidden.first { $0.window.id == host })
    desktop.recoveryHost = { $0 }
    desktop.failSaves = true
    #expect(!session.save(to: desktop))
    desktop.failSaves = false
    desktop.unnameable = [b2]
    for floating in [true, false] {
      session.model.setFloating(a1, floating)
      try #require(session.save(to: desktop))
      let saved = try desktop.store.load()
      #expect(saved.hidden.filter { $0.window.id == host } == [original])
      #expect(saved.spaces[1].windows.last == original.window)
      #expect(saved.spaces[0].floating.map(\.id).contains(a1) == floating)
    }
    #expect(desktop.missingKeys == [b2, b2])
  }

  @Test(arguments: Operation.allCases)
  func missingParkedKeyDoesNotBlockSendOrDisplayMove(operation: Operation) throws {
    var (session, desktop) = try fixture.start()
    let original = try #require(try desktop.store.load().hidden.first { $0.window.id == b2 })
    let writes = desktop.written.count
    desktop.unnameable = [b2]
    _ = try run(operation, &session, desktop).get()
    let saved = try desktop.store.load()
    #expect(saved.spaces.map { $0.windows.map(\.id) } == session.model.spaces.map(\.windows))
    #expect(Set(saved.hidden.map(\.window.id)) == Set(session.concealer.concealed.keys))
    for state in desktop.written.dropFirst(writes).dropLast() {
      #expect(state.hidden.filter { $0.window.id == b2 } == [original])
    }
    if operation == .moveSpace {
      #expect(session.setup.visible[.external(1)] == fixture.one)
      #expect(session.isShown(fixture.two))
      #expect(session.concealer.concealed[b2] == nil)
      #expect(session.stranded(desktop: desktop).isEmpty)
    } else {
      let target = operation == .sendToHidden ? fixture.two : fixture.three
      #expect(session.model.spaceID(containing: a1) == target)
      #expect(saved.hidden.filter { $0.window.id == b2 } == [original])
    }
  }

  @Test func showingTheSpaceClearsOnlyVerifiedRevealsAndKeepsMembership() throws {
    var (session, desktop) = try fixture.start()
    let home = try #require(session.concealer.concealed[b2]?.restore)
    desktop.unnameable = [b2]
    _ = try session.show(fixture.two, raise: false, desktop: desktop).get()
    #expect(session.isShown(fixture.two) && desktop.client.frames[b2] == home)
    let saved = try desktop.store.load()
    #expect(saved.spaces.map { $0.windows.map(\.id) } == session.model.spaces.map(\.windows))
    #expect(Set(saved.hidden.map(\.window.id)) == Set(session.model.spaces[0].windows))
  }

  @Test func aNewHideNeedsALiveKeyAndReportsItsWindow() throws {
    var (session, desktop) = try fixture.start()
    let before = session
    let frames = desktop.client.frames
    desktop.unnameable = [a1]
    let result = session.show(fixture.two, raise: true, desktop: desktop)
    #expect(result == .failure(.notPrepared))
    #expect(desktop.missingKeys.first == a1)
    try expectRestored(session, desktop, before, frames: frames)
  }

  @Test func aMinimizeEndingDuringAKeyGapCannotLeaveTheWindowOnTheWrongSpace() throws {
    var (session, desktop) = try fixture.start()
    let before = session
    let frames = desktop.client.frames
    desktop.unnameable = [a1]
    desktop.client.minimizedAnswers[a1] = [true, false]
    let result = session.show(fixture.two, raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("Expected a refused hide, got \(result)")
      return
    }
    #expect(failure.window == a1 && failure.error == .unprepared)
    #expect(desktop.missingKeys.first == a1)
    try expectRestored(session, desktop, before, frames: frames)
  }

  private func expectRestored(
    _ session: SpaceSession, _ desktop: ScriptedDesktop, _ before: SpaceSession,
    frames: [WindowID: CGRect]
  ) throws {
    #expect(session.model == before.model)
    #expect(session.setup == before.setup)
    #expect(session.placedFrames == before.placedFrames)
    #expect(desktop.activated.isEmpty)
    #expect(
      session.concealer.concealed.mapValues(\.restore)
        == before.concealer.concealed.mapValues(\.restore))
    for (id, frame) in frames {
      if before.concealer.concealed[id] == nil {
        #expect(desktop.client.frames[id] == frame, "\(id)")
      } else {
        let parked = try #require(desktop.client.frames[id])
        #expect(Concealer.exposure(parked, on: desktop.screens) == 0, "\(id)")
      }
    }
    let saved = try desktop.store.load()
    #expect(saved.spaces.map { $0.windows.map(\.id) } == before.model.spaces.map(\.windows))
    for (id, hidden) in before.concealer.concealed {
      #expect(saved.hidden.first { $0.window.id == id }?.restore == hidden.restore)
    }
  }

  @Test(arguments: [false, true])
  func aRefusedFinalSaveUndoesTheDisplayMove(missingParkedKey: Bool) throws {
    var (session, desktop) = try fixture.start()
    let before = session
    let frames = desktop.client.frames
    if missingParkedKey { desktop.unnameable = [b2] }
    desktop.failSaveAt = desktop.written.count + 1

    let result = session.moveSpace(toDisplayOf: fixture.three, desktop: desktop)
    #expect(result == .failure(.notSaved(stranded: [])))
    #expect(desktop.failedMoves == 1)
    try expectRestored(session, desktop, before, frames: frames)
  }

  @Test(arguments: [(Operation.sendToHidden, a1), (.moveSpace, c1)])
  func aStrandedHideCanBeRecoveredAfterRestart(operation: Operation, window: WindowID) throws {
    var (session, desktop) = try fixture.start()
    let before = session
    let frames = desktop.client.frames
    desktop.failSaveAt = desktop.written.count + 1
    desktop.client.writes[window] = 1  // the hide lands, the undo is refused

    let result = run(operation, &session, desktop)
    #expect(result == .failure(.notSaved(stranded: [window])))
    #expect(session.stranded(desktop: desktop) == [window])
    #expect(session.model == before.model && session.setup == before.setup)
    #expect(desktop.activated.isEmpty)

    let saved = try desktop.store.load()
    #expect(saved.spaces.map { $0.windows.map(\.id) } == before.model.spaces.map(\.windows))
    let record = try #require(saved.hidden.first { $0.window.id == window })
    #expect(record.restore == frames[window])
    var restarted = Concealer()
    desktop.client.writes = [:]
    let adopted = try restarted.adopt(record, screens: desktop.screens, client: desktop.client)
      .get()
    #expect(adopted)
    try restarted.reveal(window, screens: desktop.screens, client: desktop.client).get()
    #expect(desktop.client.frames[window] == frames[window])
  }
}
