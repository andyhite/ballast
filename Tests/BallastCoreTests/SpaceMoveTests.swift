import CoreGraphics
import Testing

@testable import BallastCore

private func w(_ pid: Int32, _ n: Int) -> WindowID { WindowID(pid: pid, number: n) }
private let (a1, b1, c1, d1) = (w(10, 1), w(20, 1), w(30, 1), w(40, 1))

private func screen(_ id: UInt32, x: CGFloat) -> ScreenArea {
  let cocoa = CGRect(x: x, y: -800, width: 1000, height: 800)
  return ScreenArea(id: id, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let both = [
  DisplayDescriptor(
    id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800)),
  DisplayDescriptor(
    id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1000, y: 0, width: 1000, height: 800)),
]
private let screens = [screen(1, x: 0), screen(20, x: 1000)]

@Suite struct SpaceMoveTests {
  /// Four Spaces with one window each, distributed by `roles`.
  struct Rig {
    var session: SpaceSession
    let desktop: TestDesktop<ScriptedClient>
    let app: ScriptedClient
    let s: [SpaceID]

    init(roles: [ScreenRole], focus: Int, displays: [DisplayDescriptor] = both) throws {
      var config = Configuration(
        spaces: (1...roles.count).map { .init(id: UInt64($0), name: "S\($0)") })
      let s = config.spaceOrder
      let layouts: [LayoutName] = [.stack, .grid, .grid, .stack]
      config.setMapping(
        SetupMapping(
          assignments: Dictionary(
            uniqueKeysWithValues: s.indices.map {
              (s[$0], SpaceAssignment(role: roles[$0], layout: layouts[$0]))
            })), for: DisplaySetup(hasBuiltIn: true, externalCount: 1))
      var model = SpaceModel(configuration: config)
      let windows = [a1, b1, c1, d1]
      for i in s.indices { model.adopt(windows[i], into: s[i]) }
      model.focus(windows[focus])
      app = ScriptedClient(
        Dictionary(
          uniqueKeysWithValues: windows.enumerated().map { i, id in
            (id, CGRect(x: roles[i] == .builtIn ? 100 : 1100, y: 40, width: 600, height: 400))
          }))
      desktop = TestDesktop(app, screens: screens)
      session = SpaceSession(model: model)
      session.setup.displaysChanged(displays, model: model, saved: config.mappings)
      self.s = s
      _ = try session.showShown(desktop: desktop).get()
    }

    func role(_ i: Int) -> ScreenRole? { session.setup.current?.resolution.spaces[s[i]]?.role }
    func layout(_ i: Int) -> LayoutName? { session.setup.current?.resolution.spaces[s[i]]?.layout }
    var concealed: Set<WindowID> { Set(session.concealer.concealed.keys) }
  }

  // Laptop: 1 (shown), 2. Monitor: 3 (shown, focused), 4.
  static let roles: [ScreenRole] = [.builtIn, .builtIn, .external(1), .external(1)]

  @Test func nextSpaceOnTheSourceTakesTheVacatedDisplay() throws {
    var rig = try Rig(roles: Self.roles, focus: 2)
    try #require(rig.session.setup.visible == [.builtIn: rig.s[0], .external(1): rig.s[2]])
    try #require(rig.concealed == [b1, d1])
    let before = rig.session.model
    let s = rig.s

    let report = try rig.session.moveSpace(toDisplayOf: s[0], desktop: rig.desktop).get()

    #expect(report.concealed == [a1] && report.revealed == [d1])
    #expect(rig.session.setup.visible == [.builtIn: s[2], .external(1): s[3]])
    #expect(rig.role(2) == .builtIn && rig.role(0) == .builtIn && rig.role(3) == .external(1))
    // The displaced Space is hidden but stays assigned to its display, with the others' layouts.
    #expect(rig.concealed == [a1, b1])
    #expect(
      [rig.layout(0), rig.layout(1), rig.layout(2), rig.layout(3)] == [
        .stack, .grid, .grid, .stack,
      ])
    // Order, membership, focus and the name of every Space are untouched.
    #expect(rig.session.model == before)
    #expect(rig.session.model.focusedSpace == s[2])
    #expect(rig.session.model.spaceOrder == s)
  }

  @Test func theLastSpaceOnTheSourceFallsBackToThePreviousOne() throws {
    // Monitor: 3, 4 (shown, focused). Showing 4 first leaves 3 hidden.
    var rig = try Rig(roles: Self.roles, focus: 2)
    let s = rig.s
    _ = try rig.session.show(s[3], raise: false, desktop: rig.desktop).get()
    try #require(rig.session.setup.visible == [.builtIn: s[0], .external(1): s[3]])

    let report = try rig.session.moveSpace(toDisplayOf: s[0], desktop: rig.desktop).get()

    #expect(report.concealed == [a1] && report.revealed == [c1])
    #expect(rig.session.setup.visible == [.builtIn: s[3], .external(1): s[2]])
    #expect(rig.role(3) == .builtIn && rig.role(2) == .external(1))
    #expect(rig.session.model.focusedSpace == s[3])
  }

  @Test func aLoneSpaceSwapsWithTheVisibleOneOnTheTarget() throws {
    var rig = try Rig(roles: [.builtIn, .builtIn, .external(1), .builtIn], focus: 2)
    let s = rig.s
    try #require(rig.session.setup.visible == [.builtIn: s[0], .external(1): s[2]])
    let before = rig.session.model

    let report = try rig.session.moveSpace(toDisplayOf: s[0], desktop: rig.desktop).get()

    #expect(report.concealed == [] && report.revealed == [])
    #expect(rig.session.setup.visible == [.builtIn: s[2], .external(1): s[0]])
    #expect(rig.role(2) == .builtIn && rig.role(0) == .external(1))
    #expect(rig.app.frames[c1].map { screens[0].visible.contains($0) } == true)
    #expect(rig.app.frames[a1].map { screens[1].visible.contains($0) } == true)
    // Everything else stays where it was, with its own layout.
    #expect(rig.role(1) == .builtIn && rig.role(3) == .builtIn)
    #expect(
      [rig.layout(0), rig.layout(1), rig.layout(2), rig.layout(3)] == [
        .stack, .grid, .grid, .stack,
      ])
    #expect(rig.concealed == [b1, d1])
    #expect(rig.session.model == before)
  }

  @Test func theDisplacedSpaceStaysAvailableWhenHidden() throws {
    var rig = try Rig(roles: Self.roles, focus: 2)
    let s = rig.s
    _ = try rig.session.moveSpace(toDisplayOf: s[0], desktop: rig.desktop).get()
    // Showing it again brings it back on its own display and hides what it replaces.
    let report = try rig.session.show(s[0], raise: false, desktop: rig.desktop).get()
    #expect(report.revealed == [a1] && report.concealed == [c1])
    #expect(rig.session.setup.visible[.builtIn] == s[0])
  }

  @Test(arguments: [SwitchFailure.Step.conceal, .reveal])
  func aRefusedHideOrRevealRollsBackEverything(_ step: SwitchFailure.Step) throws {
    var rig = try Rig(roles: Self.roles, focus: 2)
    let s = rig.s
    let (model, setup, concealed) = (rig.session.model, rig.session.setup, rig.concealed)
    let refused = step == .conceal ? a1 : d1
    rig.app.writes = [refused: 0]

    let result = rig.session.moveSpace(toDisplayOf: s[0], desktop: rig.desktop)

    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.window == refused && failure.step == step && failure.stranded == [])
    #expect(rig.session.model == model)
    #expect(rig.session.setup == setup)
    #expect(rig.session.setup.visible == [.builtIn: s[0], .external(1): s[2]])
    #expect(rig.role(2) == .external(1) && rig.role(0) == .builtIn)
    #expect(rig.session.model.focusedSpace == s[2])
    #expect(rig.concealed == concealed)
    #expect(rig.desktop.activated == [])
    #expect(rig.app.frames[c1]?.minX == 1100 && rig.app.frames[a1]?.minX == 100)
  }

  @Test func settlingScreensAndUnavailableTargetsChangeNothing() throws {
    var rig = try Rig(roles: Self.roles, focus: 2)
    let s = rig.s
    let (model, setup, concealed) = (rig.session.model, rig.session.setup, rig.concealed)
    func untouched(_ result: TransitionResult, _ what: String) {
      if case .success = result { Issue.record("\(what) succeeded") }
      #expect(rig.session.model == model, "\(what)")
      #expect(rig.session.setup == setup, "\(what)")
      #expect(rig.concealed == concealed, "\(what)")
      #expect(rig.desktop.activated == [], "\(what)")
    }

    let settling = rig.session.moveSpace(toDisplayOf: s[0], settling: true, desktop: rig.desktop)
    #expect(settling == .failure(.settling))
    untouched(settling, "settling")
    // A Space already on the same display, and one that does not exist.
    untouched(rig.session.moveSpace(toDisplayOf: s[3], desktop: rig.desktop), "same display")
    untouched(
      rig.session.moveSpace(toDisplayOf: SpaceID(rawValue: 99), desktop: rig.desktop), "unknown")
    rig.desktop.screens = []
    untouched(rig.session.moveSpace(toDisplayOf: s[0], desktop: rig.desktop), "no screens")
  }

  @Test func aSingleDisplayHasNowhereToMoveTo() throws {
    var rig = try Rig(roles: Self.roles, focus: 0, displays: [both[0]])
    let s = rig.s
    let (model, setup, concealed) = (rig.session.model, rig.session.setup, rig.concealed)
    for target in [s[1], s[2]] {
      let result = rig.session.moveSpace(toDisplayOf: target, desktop: rig.desktop)
      if case .success = result { Issue.record("moved to \(target)") }
    }
    #expect(rig.session.model == model && rig.session.setup == setup && rig.concealed == concealed)
  }

  // The plan names the same neighbouring display `.focusDisplay` would show.
  @Test func planChoosesTheFocusDisplayNeighbour() {
    var model = SpaceModel(names: ["Left", "Right", "Hidden"])
    let ids = model.spaceOrder
    model.focusSpace(ids[1])
    let context = ActionContext(
      displays: [
        ids[0]: CGRect(x: 0, y: 0, width: 1440, height: 900),
        ids[1]: CGRect(x: 1440, y: -200, width: 2560, height: 1440),
      ])
    let before = model
    for heading in [Heading.left, .right, .up, .down] {
      let focus = WindowActions.plan(.focusDisplay(heading), model: &model, context: context)
      let move = WindowActions.plan(.moveSpaceToDisplay(heading), model: &model, context: context)
      switch focus {
      case .show(let id): #expect(move == .moveSpace(toDisplayOf: id), "\(heading)")
      default: #expect(move == .none, "\(heading)")
      }
    }
    #expect(
      WindowActions.plan(.moveSpaceToDisplay(.left), model: &model, context: context)
        == .moveSpace(toDisplayOf: ids[0]))
    // The edge of the arrangement: nothing further right.
    #expect(
      WindowActions.plan(.moveSpaceToDisplay(.right), model: &model, context: context) == .none)
    #expect(model == before)
  }
}
