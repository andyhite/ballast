import CoreGraphics
import Testing

@testable import BallastCore

private let target = WindowID(pid: 11, number: 1)
private let front = WindowID(pid: 12, number: 1)
private let neighbor = WindowID(pid: 13, number: 1)
private let other = WindowID(pid: 14, number: 1)
private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)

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
    let display = DisplayDescriptor(
      id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1200, height: 800))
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
    _ rollback: ActionRollback? = nil, activate: Bool = false, layout: LayoutName = .stack
  ) -> TransitionResult {
    let space = session.model.space(work)!
    let desk = desktop
    var frames = desk.client.frames
    for (id, hide) in session.concealer.concealed { frames[id] = hide.restore }
    let members = space.windows.filter { session.isRevealable($0, desktop: desk) }
    let pass = LayoutPass(
      space: space, screen: 1, layout: layout,
      state: session.layoutStates[LayoutKey(space: work, screen: 1)] ?? .init(),
      input: LayoutInput(bounds: bounds, windows: members, frames: frames))
    return session.place(pass, rollback: rollback, activate: activate, desktop: desk) { _ in
      var applier = FrameApplier()
      var report = FrameReport()
      applier.apply(
        pass.placed, current: desk.client.frames, now: 0, client: desk.client, report: &report)
    }
  }

  mutating func select(_ action: WindowAction) -> TransitionResult {
    let context = ActionContext(displays: session.isShown(work) ? [work: bounds] : [:])
    let (step, rollback) = session.beginAction(action, context: context, desktop: desktop)
    #expect(step == .focus(target) || step == .show(work))
    return place(rollback, activate: true)
  }
}

@Suite struct StackVisibilityTests {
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
      let result = scene.place(rollback)
      if refuse {
        #expect(throws: TransitionRefusal.self) { try result.get() }
        #expect(
          scene.session.model == rollback.model && scene.session.setup.visible == rollback.visible)
        #expect(try desk.store.load() == saved)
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
