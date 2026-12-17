import CoreGraphics
import Testing

@testable import BallastCore

private let left = WindowID(pid: 10, number: 1)
private let first = WindowID(pid: 20, number: 1)
private let active = WindowID(pid: 20, number: 2)
private let last = WindowID(pid: 30, number: 1)
private let order = [left, first, active, last]
private let home = CGRect(x: 50, y: 50, width: 600, height: 400)
private let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)
private let displays = [
  DisplayDescriptor(
    id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1200, height: 800))
]

private func start() throws -> (SpaceSession, ScriptedDesktop) {
  var model = SpaceModel(names: ["Work"])
  for id in order { model.adopt(id) }
  model.group(active, with: first)
  model.group(last, with: first)
  model.focus(active)
  var session = SpaceSession(model: model)
  session.setup.displaysChanged(displays, model: model, saved: [:])
  let client = ScriptedClient(Dictionary(uniqueKeysWithValues: order.map { ($0, home) }))
  let desktop = ScriptedDesktop(
    client, screens: [ScreenArea(id: 1, frame: screen, visible: screen, primaryHeight: 800)])
  _ = try session.showShown(desktop: desktop).get()
  try #require(Set(session.concealer.concealed.keys) == [first, last])
  try #require(session.stranded(desktop: desktop).isEmpty && session.overflowed.isEmpty)
  return (session, desktop)
}

@Suite struct StackVisibilityRecoveryTests {
  enum Exit: CaseIterable { case showAllOrQuit, update, pause }

  @Test(arguments: Exit.allCases)
  func deniedRestoreRetainsOnlyTheUnresolvedMemberUntilRetry(_ exit: Exit) throws {
    var (session, desk) = try start()
    let before = session.model
    var recovery = Recovery()
    func restore() -> [WindowID] {
      switch exit {
      case .showAllOrQuit:
        return recovery.revealAll(
          live: { _ in true }, now: 0, concealer: &session.concealer, unminimizable: { _ in true },
          screens: desk.screens, client: desk.client)
      case .update:
        return recovery.revealForUpdate(
          live: { _ in true }, now: 0, concealer: &session.concealer, unminimizable: { _ in true },
          screens: desk.screens, client: desk.client)
      case .pause:
        return recovery.revealForPause(
          live: { _ in true }, concealer: &session.concealer, appHidden: { _ in false },
          screens: desk.screens, client: desk.client)
      }
    }
    desk.client.unreadable = [first]
    #expect(restore() == [first])
    #expect(session.model == before && desk.client.frames[last] == home)
    #expect(session.save(to: desk))
    let pending = try desk.store.load()
    #expect(pending.hidden.map(\.window.id) == [first] && pending.hidden.first?.restore == home)
    #expect(pending.spaces.first?.stackGroups.first?.active.id == active)
    desk.client.unreadable = []
    #expect(restore().isEmpty)
    #expect(session.save(to: desk))
    #expect(try desk.store.load().hidden.isEmpty)
    #expect(session.model == before && desk.client.frames.values.allSatisfy { $0 == home })
    if exit == .pause {
      let failed = session.resume(focused: last, displays: displays, saved: [:], desktop: desk)
      #expect(failed == [])
      _ = try session.showShown(desktop: desk).get()
      #expect(session.model.focusTarget == last && session.model.spaces[0].windows == order)
      #expect(session.model.spaces[0].stackGroups.first?.active == last)
      #expect(Set(session.concealer.concealed.keys) == [first, active])
    }
    #expect(desk.activated.isEmpty)
  }

  @Test func carriedParkDoesNotBlockPlacementOrSwitchesBeforeRetry() throws {
    let (_, desk) = try start()
    var recovery = Recovery(try desk.store.load())
    var model = SpaceModel(names: ["Work", "Away"])
    for id in order { try #require(recovery.place(id, key: desk.key(id)!, in: &model)) }
    model.focus(active)
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(displays, model: model, saved: [:])
    let work = model.spaces[0]
    let away = model.spaces[1].id
    desk.client.unreadable = [last]
    #expect(session.retryRecovery(&recovery, now: 0, settling: false, desktop: desk))
    desk.carried = recovery
    let original = try #require(recovery.leftover.hidden.first)
    try #require(original.window == desk.key(last) && original.parked != nil)
    let writes = desk.written.count
    let moves = desk.client.moved.count
    desk.placement = { $0 == last ? .failure(.unresponsive) : .success(true) }
    _ = try session.showShown(desktop: desk).get()
    let members = work.windows.filter { !desk.hasCarriedPark($0) }
    #expect(members == [left, first, active])
    let pass = LayoutPass(
      space: work, screen: 1, layout: .stack, state: SpaceLayoutState(),
      input: LayoutInput(bounds: screen, windows: members))
    _ = try session.place(pass, desktop: desk) { _ in }.get()
    #expect(session.placedFrames[work.id]?.map(\.window) == [left, active])
    _ = try session.show(away, raise: false, desktop: desk).get()
    _ = try session.show(work.id, raise: false, desktop: desk).get()
    #expect(session.isShown(work.id) && session.model.spaces[0].windows == order)
    #expect(!desk.client.moved.dropFirst(moves).contains(last))
    #expect(desk.client.frames[last] == original.parked && session.concealer.concealed[last] == nil)
    for state in desk.written.dropFirst(writes) {
      #expect(state.hidden.filter { $0.window == original.window } == [original])
    }

    desk.placement = nil
    desk.client.unreadable = []
    #expect(!session.retryRecovery(&recovery, now: 3, settling: false, desktop: desk))
    #expect(session.retryRecovery(&recovery, now: 4, settling: false, desktop: desk))
    desk.carried = recovery
    #expect(recovery.leftover.hidden.isEmpty && session.concealer.concealed[last]?.restore == home)
    _ = try session.showShown(desktop: desk).get()
    #expect(try desk.store.load().hidden.filter { $0.window == original.window } == [original])
  }

  @Test func anUnnamedInactiveMemberCannotUseACarriedPark() throws {
    let (before, desk) = try start()
    var session = SpaceSession(model: before.model)
    session.setup = before.setup
    desk.carried = Recovery(try desk.store.load())
    desk.unnameable = [last]
    let moves = desk.client.moved
    #expect(session.showShown(desktop: desk) == .failure(.notPrepared))
    #expect(desk.client.moved == moves)
  }

  @Test func crashRecoveryTakesOverWithoutFlashingInactiveMembers() throws {
    let (_, desk) = try start()
    var recovery = Recovery(try desk.store.load())
    var model = SpaceModel(names: ["Work"])
    for id in order.reversed() { #expect(recovery.place(id, key: desk.key(id)!, in: &model)) }
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(displays, model: model, saved: [:])
    let moves = desk.client.moved
    for denied in [true, false] {
      desk.client.unreadable = denied ? [last] : []
      desk.carried = recovery
      #expect(session.retryRecovery(&recovery, now: 1, force: true, settling: false, desktop: desk))
      desk.carried = recovery
      #expect(session.save(to: desk))
      #expect(recovery.leftover.hidden.map(\.window.id) == (denied ? [last] : []))
      #expect(Set(try desk.store.load().hidden.map(\.window.id)) == [first, last])
      #expect(session.model.spaces[0].windows == order)
      #expect(session.model.spaces[0].stackGroups.first?.active == active)
    }
    _ = try session.showShown(desktop: desk).get()
    #expect(desk.client.moved == moves && desk.activated.isEmpty)
    #expect(session.stranded(desktop: desk).isEmpty)
    let kept = recovery.revealAll(
      live: { _ in true }, now: 2, concealer: &session.concealer, unminimizable: { _ in true },
      screens: desk.screens, client: desk.client)
    #expect(kept.isEmpty && desk.client.frames.values.allSatisfy { $0 == home })
  }
}
