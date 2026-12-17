import CoreGraphics
import Testing

@testable import BallastCore

private let target = WindowID(pid: 11, number: 1)
private let front = WindowID(pid: 12, number: 1)
private let neighbor = WindowID(pid: 13, number: 1)
private let other = WindowID(pid: 14, number: 1)
private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
private let display = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1200, height: 800))

private struct Scene {
  var session: SpaceSession
  let desktop: ScriptedDesktop
  let work: SpaceID
  let away: SpaceID

  init() throws {
    var model = SpaceModel(names: ["Work", "Away"])
    work = model.spaceOrder[0]
    away = model.spaceOrder[1]
    for id in [neighbor, target, front] { model.adopt(id) }
    model.group(front, with: target)
    model.adopt(other, into: away)
    model.focus(front)
    session = SpaceSession(model: model)
    session.setup.displaysChanged([display], model: model, saved: [:])
    let frames = Dictionary(
      uniqueKeysWithValues: [neighbor, target, front, other].map { ($0, bounds) })
    desktop = ScriptedDesktop(
      ScriptedClient(frames),
      screens: [ScreenArea(id: 1, frame: bounds, visible: bounds, primaryHeight: 800)])
    _ = try session.showShown(desktop: desktop).get()
    _ = try place().get()
  }

  mutating func place(
    _ rollback: ActionRollback? = nil, focus: LayoutFocus = .none, layout: LayoutName = .stack
  ) -> TransitionResult {
    let space = session.model.space(work)!
    let desk = desktop
    var frames = desk.client.frames
    for (id, hide) in session.concealer.concealed { frames[id] = hide.restore }
    let members = space.windows.filter { session.isRevealable($0, desktop: desk) }
    let pass = LayoutPass(
      space: space, screen: 1, role: .builtIn, layout: layout,
      state: session.layoutStates[LayoutKey(space: work, role: .builtIn)] ?? .init(),
      input: LayoutInput(bounds: bounds, windows: members, frames: frames))
    return session.place(pass, rollback: rollback, focus: focus, desktop: desk) { _ in
      var applier = FrameApplier()
      var report = FrameReport()
      applier.apply(
        pass.placed, current: desk.client.frames, now: 0, client: desk.client, report: &report)
    }
  }

  mutating func select(_ action: WindowAction, layout: LayoutName = .stack) -> TransitionResult {
    let context = ActionContext(
      displays: session.isShown(work) ? [work: bounds] : [:], layout: layout)
    let (step, rollback) = session.beginAction(action, context: context, desktop: desktop)
    if case .show(let space) = step {
      guard session.layoutFocus(for: space, action: action, desktop: desktop) != nil else {
        return session.show(space, raise: true, rollback: rollback, desktop: desktop)
      }
      session.model.focusSpace(space)
    } else {
      #expect(step == .focus(target))
    }
    return place(rollback, focus: .activate, layout: layout)
  }
}

@Suite struct StackVisibilityTests {
  @Test(arguments: [LayoutName.stack, .grid, .bsp, .track, .scrolling, .monocle])
  func joinedTileSurvivesCyclingFloatingAndRelaunch(_ layout: LayoutName) throws {
    var scene = try Scene()
    let desk = scene.desktop
    let third = WindowID(pid: 15, number: 1)
    desk.client.frames[third] = bounds
    scene.session.model.adopt(third, into: scene.work)
    scene.session.model.reorder(third, to: 0)
    _ = try scene.place().get()

    // Join through the parked icon, not the member currently on screen.
    let (step, rollback) = scene.session.beginAction(
      .groupWindow(third, with: target), context: .init(), desktop: desk)
    try #require(step == .arrange)
    let joined = scene.session.arrangeDetached(rollback: rollback, desktop: desk)
    _ = try #require(joined).get()
    let order = [neighbor, target, front, third]
    #expect(scene.session.model.spaces[0].windows == order)
    #expect(desk.activated.last == third)
    _ = try scene.place(layout: layout).get()
    let tile = try #require(desk.client.frames[third])
    let beside = try #require(desk.client.frames[neighbor])
    let next = try #require(ShortcutAction.named("next-member")?.action)
    _ = try scene.select(next, layout: layout).get()
    #expect(desk.activated.last == target && desk.client.frames[target] == tile)
    #expect(desk.client.frames[neighbor] == beside)
    #expect(scene.session.overflowed.isDisjoint(with: [front, third]))
    let groups = scene.session.model.spaces[0].stackGroups
    #expect(groups.map(\.members) == [[target, front, third]] && groups.first?.active == target)

    _ = try scene.place(layout: .floating).get()
    #expect(Set(scene.session.concealer.concealed.keys) == [other])
    _ = try scene.place().get()
    #expect(Set(scene.session.concealer.concealed.keys) == [front, third, other])
    let right = try #require(desk.client.frames[target])
    var recovery = Recovery()
    let held = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &scene.session.concealer,
      screens: desk.screens, client: desk.client)
    #expect(held.isEmpty && desk.client.frames.values.allSatisfy { bounds.intersects($0) })
    try #require(scene.session.save(to: desk))
    let saved = try desk.store.load()
    #expect(saved.hidden.isEmpty)

    var restart = Recovery(saved)
    var model = SpaceModel(names: ["Work", "Away"])
    for id in (order + [other]).reversed() {
      try #require(restart.place(id, key: desk.key(id)!, in: &model))
    }
    #expect(model.spaces[0].windows == order && model.spaces[0].stackGroups == groups)
    scene.session = SpaceSession(model: model)
    scene.session.setup.displaysChanged([display], model: model, saved: [:])
    _ = try scene.session.showShown(desktop: desk).get()
    _ = try scene.place().get()
    #expect(desk.client.frames[target] == right)
    #expect(Set(try desk.store.load().hidden.map(\.window.id)) == [front, third, other])
  }

  @Test(arguments: [WindowAction.focusWindow(target), .cycleMember(nil, .next)])
  func selectingByIconOrKeyReplacesOnlyTheShownMember(action: WindowAction) throws {
    var scene = try Scene()
    let order = scene.session.model.spaces[0].windows
    let tile = scene.desktop.client.frames[front]
    let otherTile = scene.desktop.client.frames[neighbor]
    _ = try scene.select(action).get()
    #expect(scene.session.model.spaces[0].windows == order)
    #expect(scene.session.model.focusTarget == target && scene.desktop.activated == [target])
    #expect(scene.desktop.client.frames[target] == tile)
    #expect(scene.desktop.client.frames[neighbor] == otherTile)
    #expect(scene.session.concealer.concealed[front] != nil)
  }

  @Test(arguments: [true, false])
  func observedActivationNeverActivatesTheAppAgain(acrossSpaces: Bool) throws {
    var scene = try Scene()
    let desk = scene.desktop
    let tile = desk.client.frames[front]
    if acrossSpaces { _ = try scene.session.show(scene.away, raise: false, desktop: desk).get() }
    let rollback = ActionRollback(model: scene.session.model, setup: scene.session.setup)
    let saved = try desk.store.load()
    for refuse in [true, false] {
      desk.client.writes[target] = refuse ? 0 : nil
      #expect(scene.session.focus(target, desktop: desk) == .layout)
      let result = scene.place(rollback, focus: .observed)
      if refuse {
        #expect(throws: TransitionRefusal.self) { try result.get() }
        #expect(scene.session.setup.visible == rollback.visible)
        if acrossSpaces {
          #expect(try desk.store.load() == saved)
          // A hidden Space's switch is transactional: the model goes back too.
          #expect(scene.session.model == rollback.model)
        } else {
          // A shown Space keeps the observed focus; targeting follows it.
          #expect(try desk.store.load().hidden == saved.hidden)
          #expect(scene.session.model.focusTarget == target)
        }
      } else {
        #expect(try result.get().revealed.contains(target))
        #expect(scene.session.model.focusTarget == target && desk.client.frames[target] == tile)
        #expect(scene.session.focus(target, desktop: desk) == .focused)
      }
      #expect(desk.activated.isEmpty)
    }
  }

  @Test(arguments: [true, false])
  func revealAndFocusAreOneTransaction(acrossSpaces: Bool) throws {
    var scene = try Scene()
    let desk = scene.desktop
    let tile = desk.client.frames[front]
    let left = desk.client.frames[neighbor]
    if acrossSpaces { _ = try scene.session.show(scene.away, raise: false, desktop: desk).get() }
    let before = scene.session
    let frames = desk.client.frames
    let file = try desk.store.load()
    let outgoing = acrossSpaces ? other : front
    let action: WindowAction = acrossSpaces ? .focusWindow(target) : .focusPrevious
    for failure in ["journal", "outgoing", "incoming", "activate", "access"] {
      desk.failSaves = failure == "journal"
      desk.client.writes = [:]
      if failure == "outgoing" { desk.client.writes[outgoing] = 0 }
      if failure == "incoming" { desk.client.writes[target] = 0 }
      desk.refusesFocus = failure == "activate"
      desk.client.unreadable = failure == "access" ? [target] : []
      let result = scene.select(action)
      #expect(throws: TransitionRefusal.self) { try result.get() }
      #expect(scene.session.model == before.model && scene.session.setup == before.setup)
      #expect(scene.session.placedFrames == before.placedFrames && scene.session.overflowed.isEmpty)
      #expect(desk.client.frames == frames && desk.activated.isEmpty)
      #expect(try desk.store.load() == file)
    }
    desk.client.unreadable = []
    let count = desk.written.count
    let report = try scene.select(action).get()
    let pending = desk.written[count]
    #expect(pending.spaces[0].stackGroups.first?.active.id == front)
    #expect(pending.hidden.contains { $0.window.id == outgoing && $0.restore == frames[outgoing] })
    #expect(report.revealed.contains(target) && !report.revealed.contains(front))
    #expect(scene.session.model.focusTarget == target && scene.session.isShown(scene.work))
    #expect(scene.session.model.spaces[0].windows == [neighbor, target, front])
    #expect(desk.client.frames[target] == tile && desk.client.frames[neighbor] == left)
    #expect(desk.activated == [target] && scene.session.stranded(desktop: desk).isEmpty)
    #expect(try desk.store.load().spaces[0].stackGroups.first?.active.id == target)
    #expect(scene.session.focus(target, desktop: desk) == .focused)
    #expect(desk.activated == [target])
  }

  enum WrongTile: CaseIterable { case redirected, clamped, ignoredAfterShowAll }

  @Test(arguments: WrongTile.allCases)
  func wrongTileRefusesSelectionBeforeActivation(_ fault: WrongTile) throws {
    var scene = try Scene()
    let desk = scene.desktop
    let left = try #require(desk.client.frames[neighbor])
    let tile = try #require(desk.client.frames[front])
    switch fault {
    case .redirected: desk.client.redirectNext[target] = left
    case .clamped: desk.client.clamped[target] = left
    case .ignoredAfterShowAll:
      var recovery = Recovery()
      let kept = recovery.revealAll(
        live: { _ in true }, now: 0, concealer: &scene.session.concealer,
        screens: desk.screens, client: desk.client)
      try #require(kept.isEmpty && scene.session.save(to: desk))
      desk.client.ignoresMoves = [target]
    }
    let before = scene.session
    let frames = desk.client.frames
    let saved = try desk.store.load()
    guard case .failure(.failed(let failure)) = scene.select(.focusWindow(target)) else {
      Issue.record("Accepted a group member outside its tile")
      return
    }
    #expect(failure.window == target && failure.step == .reveal)
    #expect(failure.error == .notRestored(fault == .ignoredAfterShowAll ? bounds : left))
    #expect(scene.session.model == before.model && scene.session.setup == before.setup)
    #expect(scene.session.placedFrames == before.placedFrames && desk.activated.isEmpty)
    #expect(desk.client.frames[front] == tile && desk.client.frames[neighbor] == left)
    if fault == .clamped {
      #expect(failure.stranded == [target] && scene.session.concealer.uncertain == [target])
      let pending = try desk.store.load()
      #expect(pending.spaces == saved.spaces)
      #expect(pending.hidden.contains { $0.window.id == target && $0.restore == bounds })
    } else {
      #expect(failure.stranded.isEmpty && desk.client.frames == frames)
      #expect(try desk.store.load() == saved)
    }
    desk.client.clamped = [:]
    desk.client.ignoresMoves = []
    _ = try scene.select(.focusWindow(target)).get()
    #expect(desk.activated == [target] && desk.client.frames[target] == tile)
    #expect(scene.session.model.focusTarget == target)
    #expect(scene.session.stranded(desktop: desk).isEmpty)
    #expect(try desk.store.load().spaces[0].stackGroups.first?.active.id == target)
  }

  @Test(arguments: [true, false], [true, false])
  func ownerExclusionBlocksOnlyExplicitPicks(appHidden: Bool, beforeLeaving: Bool) throws {
    var scene = try Scene()
    let desk = scene.desktop
    func exclude() {
      if appHidden { desk.hiddenApps = [front.pid] } else { desk.client.minimized = [front] }
    }
    if beforeLeaving { exclude() }
    _ = try scene.session.show(scene.away, raise: false, desktop: desk).get()
    if !beforeLeaving { exclude() }
    let before = scene.session
    let saved = try desk.store.load()
    let frames = desk.client.frames
    #expect(scene.select(.focusWindow(front)) == .failure(.notPrepared))
    #expect(scene.session.model == before.model && scene.session.setup == before.setup)
    #expect(desk.client.frames == frames && desk.activated.isEmpty)
    #expect(try desk.store.load() == saved)

    let report = try scene.select(.showSpace(scene.work)).get()
    #expect(report.revealed == [neighbor] && scene.session.isShown(scene.work))
    var expected = before.model
    expected.focus(neighbor)
    #expect(scene.session.model.spaces[0] == expected.spaces[0])
    #expect(desk.client.frames[front] == frames[front] && desk.activated == [neighbor])
    #expect(desk.released.isEmpty)
    #expect(!scene.session.isRevealable(front, desktop: desk))
    #expect(scene.session.concealer.concealed[front] == before.concealer.concealed[front])
    #expect(scene.session.concealer.concealed[target] == before.concealer.concealed[target])
    #expect(try desk.store.load().spaces[0].stackGroups.first?.active.id == front)
  }

  @Test func returningToASpaceAllowsANeighborToClampItsSize() throws {
    var scene = try Scene()
    let desk = scene.desktop
    let tile = desk.client.frames[front]
    _ = try scene.session.show(scene.away, raise: false, desktop: desk).get()
    let smaller = CGRect(x: 0, y: 0, width: 400, height: 400)
    desk.client.clamped[neighbor] = smaller
    _ = try scene.select(.showSpace(scene.work)).get()
    #expect(desk.client.frames[neighbor] == smaller && desk.client.frames[front] == tile)
    #expect(desk.activated == [front] && scene.session.isShown(scene.work))
  }

  @Test func failedRollbackKeepsBothFramesUntilRetry() throws {
    var scene = try Scene()
    let desk = scene.desktop
    let old = scene.session.model
    let tile = desk.client.frames[front]
    desk.client.writes = [front: 1, target: 0]
    guard case .failure(.failed(let failure)) = scene.select(.focusWindow(target)) else {
      Issue.record("Expected the second move to fail")
      return
    }
    #expect(failure.window == target && failure.stranded == [front])
    #expect(scene.session.model == old && scene.session.stranded(desktop: desk) == [front])
    let saved = try desk.store.load()
    #expect(saved.hidden.contains { $0.window.id == front && $0.restore == tile })
    #expect(saved.hidden.contains { $0.window.id == target && $0.restore == bounds })
    desk.client.writes = [:]
    _ = try scene.session.showShown(desktop: desk).get()
    #expect(desk.client.frames[front] == tile && scene.session.stranded(desktop: desk).isEmpty)
    #expect(scene.session.model == old && desk.activated.isEmpty)
  }

  @Test func failedFinalWriteRestoresThePreviousSelectionAndJournal() throws {
    var scene = try Scene()
    let desk = scene.desktop
    let old = scene.session.model
    let frames = desk.client.frames
    desk.failSaveAt = desk.written.count + 1
    #expect(scene.select(.focusPrevious) == .failure(.notSaved(stranded: [])))
    #expect(scene.session.model == old && desk.client.frames == frames)
    #expect(try desk.store.load().spaces[0].stackGroups.first?.active.id == front)
    desk.failSaveAt = nil
    #expect(scene.session.save(to: desk))
    #expect(Set(try desk.store.load().hidden.map(\.window.id)) == [target, other])
  }

  @Test func floatingAndOwnerHidesDoNotDissolveOrSelectASibling() throws {
    var scene = try Scene()
    let desk = scene.desktop
    let model = scene.session.model
    desk.hiddenApps = [target.pid]
    #expect(scene.select(.focusPrevious) == .failure(.notPrepared))
    _ = try scene.place(layout: .floating).get()
    #expect(scene.session.concealer.concealed[target] != nil && scene.session.model == model)
    desk.hiddenApps = []
    desk.client.minimized = [target]
    _ = try scene.place(layout: .floating).get()
    #expect(desk.client.minimized == [target] && scene.session.model == model)
    desk.client.minimized = []
    _ = try scene.place(layout: .floating).get()
    _ = try scene.session.showShown(desktop: desk).get()
    #expect(Set(scene.session.concealer.concealed.keys) == [other])
    desk.hiddenApps = [target.pid]
    _ = try scene.place().get()
    #expect(scene.session.concealer.concealed[target] == nil)
    desk.hiddenApps = []
    _ = try scene.place().get()
    #expect(Set(scene.session.concealer.concealed.keys) == [target, other])
    #expect(scene.session.model == model && desk.activated.isEmpty)
  }
}
