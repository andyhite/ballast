import BallastCore
import CoreGraphics
import Foundation
import Testing

// A switch or send the desktop refuses, run the way WindowObserver runs it: real planning,
// the shown Space changed, a PlacementPlan, the concealer against an app that refuses to move.
// After the rollback the model and the shown Spaces are exactly as before the action, the
// saved state brings that back, and a window opened next joins the Space still on screen.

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

/// Moves windows exactly where asked, except the ones it refuses.
private final class App: ConcealClient {
  var frames: [WindowID: CGRect]
  var refused: Set<WindowID> = []

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    frames[window].map { .success($0) } ?? .failure(.rejected)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    if refused.contains(window) { return .failure(.rejected) }
    frames[window] = target
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> { .success(false) }
  func unminimize(_ window: WindowID) -> Result<Void, FrameError> { .failure(.rejected) }
}

private func key(_ id: WindowID) -> WindowKey? {
  WindowKey(pid: id.pid, started: 1, number: id.number)
}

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
    let app = App(
      Dictionary(
        uniqueKeysWithValues: [a1, a2, b1, b2, c1].map { id in
          (id, CGRect(x: id == c1 ? 1100 : 100, y: 40, width: 600, height: 400))
        }))
    var setup = SetupTracker()
    setup.displaysChanged(displays, model: model, saved: config.mappings)
    try #require(setup.visible == [.builtIn: one, .external(1): s[2]])
    var concealer = Concealer()
    let hid = concealer.switchSpaces(conceal: [b1, b2], reveal: [], screens: screens, client: app)
    #expect(hid.failure == nil)
    let original = model
    let shown = setup.visible
    let context = ActionContext(
      displays: [one: screens[0].frame, s[2]: screens[1].frame],
      resolution: setup.current?.resolution)

    /// switchSpace: show the Space, focus it, hide and show what the new plan says.
    func show(_ target: SpaceID) throws -> SwitchReport {
      let showed = setup.show(target)
      #expect(showed)
      model.focusSpace(target)
      let plan = try #require(
        PlacementPlan(
          model: model, arrangement: setup.current!, visible: setup.visible, screens: screens,
          concealed: Set(concealer.concealed.keys)))
      return concealer.switchSpaces(
        conceal: plan.conceal, reveal: plan.reveal, screens: screens, client: app)
    }

    let refused = fault == .reveal ? b1 : trigger == .sendAndFollow ? a1 : a2
    app.refused = [refused]
    let rollback: ActionRollback
    let report: SwitchReport
    switch trigger {
    case .menuSelection:
      let step: ActionStep
      (step, rollback) = WindowActions.begin(
        .focusWindow(b2), model: &model, setup: setup, context: context)
      #expect(step == .show(two))
      report = try show(two)
    case .externalActivation:
      rollback = ActionRollback(model: model, setup: setup)
      let focused = model.focus(b2)
      #expect(focused)
      report = try show(two)
    case .inactiveSend, .sendAndFollow:
      let step: ActionStep
      let action: WindowAction =
        trigger == .inactiveSend ? .sendWindow(a2, to: two) : .send(to: two, follow: true)
      (step, rollback) = WindowActions.begin(action, model: &model, setup: setup, context: context)
      guard case .send(let id, _, _, _, _) = step else {
        Issue.record("\(step)")
        return
      }
      // send: two is not shown, so the window is hidden.
      report = concealer.switchSpaces(conceal: [id], reveal: [], screens: screens, client: app)
    }
    // The failure names the window that refused.
    #expect(report.failure?.window == refused)
    #expect(report.failure?.step == fault)
    #expect(report.failure?.stranded == [])

    rollback.restore(&model, &setup)
    #expect(model == original)
    #expect(setup.visible == shown)
    #expect(model.focusedSpace == one && model.previousSpace == s[2] && model.focusTarget == a1)
    #expect(model.space(one)?.recency == [a1, a2] && model.space(one)?.floating == [a2])
    // Space two's windows are still hidden, and nothing shown was left parked.
    #expect(Set(concealer.concealed.keys) == [b1, b2])
    for id in [a1, a2, c1] { #expect(app.frames[id]?.minY == 40, "\(id)") }

    // Saved and loaded again, the state is the rolled-back one with two's hide records.
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try store.save(
      RecoveryState(model: model, shown: model.focusedSpace, concealer: concealer, key: key))
    let loaded = try store.load()
    #expect(loaded.shown == one.rawValue)
    #expect(Set(loaded.hidden.map(\.window.id)) == [b1, b2])

    var next = SpaceModel(configuration: config)
    var recovery = Recovery(loaded)
    if let space = recovery.shown { next.focusSpace(space) }
    for id in [c1, b2, a2, b1, a1] {
      let placed = recovery.place(id, key: key(id)!, in: &next)
      #expect(placed)
    }
    #expect(next.spaces.map(\.windows) == original.spaces.map(\.windows))
    let opened = w(40, 1)
    next.adopt(opened)
    #expect(next.spaceID(containing: opened) == one)
  }
}
