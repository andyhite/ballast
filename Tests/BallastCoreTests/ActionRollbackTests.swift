import BallastCore
import CoreGraphics
import Foundation
import Testing

// A switch or send the desktop refuses, run through the production path WindowObserver uses
// (SpaceSession.show, .focus and .send) against an app that refuses to move. After the
// rollback the model and the shown Spaces are exactly as before the action, the saved state
// brings that back, and a window opened next joins the Space still on screen.

private func w(_ pid: Int32, _ n: Int) -> WindowID { WindowID(pid: pid, number: n) }
private let (a1, a2, b1, b2, c1) = (w(10, 1), w(10, 2), w(20, 1), w(20, 2), w(30, 1))

private func screen(_ id: UInt32, x: CGFloat) -> ScreenArea {
  let cocoa = CGRect(x: x, y: -800, width: 1000, height: 800)
  return ScreenArea(id: id, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let displays = [
  DisplayDescriptor(
    id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800)),
  DisplayDescriptor(
    id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1000, y: 0, width: 1000, height: 800)),
]
private let screens = [screen(1, x: 0), screen(20, x: 1000)]

@Suite struct ActionRollbackTests {
  enum Trigger: CaseIterable { case menuSelection, externalActivation, inactiveSend, sendAndFollow }

  // Spaces one and two share the laptop, the third has the monitor. One is shown and focused;
  // the third was focused before it.
  let config: Configuration = {
    var config = Configuration(spaces: (1...3).map { .init(id: UInt64($0), name: "Space \($0)") })
    let s = config.spaceOrder
    let roles: [ScreenRole] = [.builtIn, .builtIn, .external(1)]
    config.setMapping(
      SetupMapping(
        assignments: Dictionary(
          uniqueKeysWithValues: s.indices.map {
            (s[$0], SpaceAssignment(role: roles[$0], layout: .stack))
          })), for: DisplaySetup(hasBuiltIn: true, externalCount: 1))
    return config
  }()

  @Test(arguments: [
    (Trigger.menuSelection, SwitchFailure.Step.conceal),
    (.menuSelection, .reveal),
    (.externalActivation, .conceal),
    (.externalActivation, .reveal),
    (.inactiveSend, .conceal),
    (.sendAndFollow, .conceal),
  ])
  func aRefusedSwitchOrSendPutsEverythingBack(_ trigger: Trigger, _ fault: SwitchFailure.Step)
    throws
  {
    let s = config.spaceOrder
    let (one, two) = (s[0], s[1])
    var model = SpaceModel(configuration: config)
    for (id, space) in [(a1, one), (a2, one), (b1, two), (b2, two), (c1, s[2])] {
      model.adopt(id, into: space)
    }
    model.setFloating(a2, true)
    for id in [b2, b1, c1, a2, a1] { model.focus(id) }
    let app = ScriptedClient(
      Dictionary(
        uniqueKeysWithValues: [a1, a2, b1, b2, c1].map { id in
          (id, CGRect(x: id == c1 ? 1100 : 100, y: 40, width: 600, height: 400))
        }))
    let desktop = TestDesktop(app, screens: screens)
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(displays, model: model, saved: config.mappings)
    try #require(session.setup.visible == [.builtIn: one, .external(1): s[2]])
    #expect((try? session.showShown(desktop: desktop).get())?.concealed == [b1, b2])
    let original = session.model
    let shown = session.setup.visible
    let context = ActionContext(
      displays: [one: screens[0].frame, s[2]: screens[1].frame],
      resolution: session.setup.current?.resolution)

    let refused = fault == .reveal ? b1 : trigger == .sendAndFollow ? a1 : a2
    app.writes = [refused: 0]
    let result: TransitionResult
    switch trigger {
    case .menuSelection:
      let (step, rollback) = WindowActions.begin(
        .focusWindow(b2), model: &session.model, setup: session.setup, context: context)
      #expect(step == .show(two))
      result = session.show(two, raise: true, rollback: rollback, desktop: desktop)
    case .externalActivation:
      guard case .switched(let switched) = session.focus(b2, desktop: desktop) else {
        Issue.record("no switch")
        return
      }
      result = switched
    case .inactiveSend, .sendAndFollow:
      let action: WindowAction =
        trigger == .inactiveSend ? .sendWindow(a2, to: two) : .send(to: two, follow: true)
      let (step, rollback) = WindowActions.begin(
        action, model: &session.model, setup: session.setup, context: context)
      guard case .send(let id, let from, _, let to, let follow) = step else {
        Issue.record("\(step)")
        return
      }
      // Two is not shown, so the window is hidden; the follow never starts.
      let sent = session.send(
        id, from: from, to: to, follow: follow, rollback: rollback, desktop: desktop)
      #expect(sent.followed == nil)
      result = sent.sent
    }
    // The failure names the window that refused.
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.window == refused)
    #expect(failure.step == fault)
    #expect(failure.stranded == [])

    let after = session.model
    #expect(after == original)
    #expect(session.setup.visible == shown)
    #expect(after.focusedSpace == one && after.previousSpace == s[2] && after.focusTarget == a1)
    #expect(after.space(one)?.recency == [a1, a2] && after.space(one)?.floating == [a2])
    // Space two's windows are still hidden, and nothing shown was left parked.
    #expect(Set(session.concealer.concealed.keys) == [b1, b2])
    for id in [a1, a2, c1] { #expect(app.frames[id]?.minY == 40, "\(id)") }
    #expect(desktop.activated == [])

    // The state the rollback saved brings back the rolled-back model with two's hide records.
    let loaded = try desktop.store.load()
    #expect(loaded.shown == one.rawValue)
    #expect(Set(loaded.hidden.map(\.window.id)) == [b1, b2])

    var next = SpaceModel(configuration: config)
    var recovery = Recovery(loaded)
    if let space = recovery.shown { next.focusSpace(space) }
    for id in [c1, b2, a2, b1, a1] {
      let placed = recovery.place(id, key: desktop.key(id)!, in: &next)
      #expect(placed)
    }
    #expect(next.spaces.map(\.windows) == original.spaces.map(\.windows))
    let opened = w(40, 1)
    next.adopt(opened)
    #expect(next.spaceID(containing: opened) == one)
  }
}
