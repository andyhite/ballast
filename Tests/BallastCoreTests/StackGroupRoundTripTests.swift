import CoreGraphics
import Testing

@testable import BallastCore

private func w(_ pid: Int32, _ n: Int) -> WindowID { WindowID(pid: pid, number: n) }
private func key(_ id: WindowID) -> WindowKey {
  WindowKey(pid: id.pid, started: 1, number: id.number)
}

private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
private let screens = [ScreenArea(id: 1, frame: bounds, visible: bounds, primaryHeight: 800)]

private func adopting(_ delta: WindowDelta) -> [WindowID: Adoption] {
  var decisions: [WindowID: Adoption] = [:]
  for id in delta.added { decisions[id] = .place(space: nil, floating: false) }
  return decisions
}

@Suite struct StackGroupRoundTripTests {
  enum Exit: CaseIterable { case clean, update, crash }

  /// A stack in the Space nobody is looking at: every member is parked, the selection is not
  /// the last member, and the next launch lists the windows in reverse.
  @Test(arguments: Exit.allCases)
  func stacksSurviveEveryExitAndEveryMemberIsRevealed(exit: Exit) throws {
    let work = w(10, 1)
    let stacked = (1...3).map { w(20, $0) }
    let loose = w(20, 4)
    let all = [work] + stacked + [loose]
    let home = Dictionary(
      uniqueKeysWithValues: all.enumerated().map {
        ($1, CGRect(x: 100, y: 40 + CGFloat($0) * 20, width: 600, height: 400))
      })
    let client = ScriptedClient(home)
    let desktop = TestDesktop(client, screens: screens)

    var model = SpaceModel(names: ["Work", "Home"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    model.adopt(work, into: one)
    for id in stacked + [loose] { model.adopt(id, into: two) }
    model.group(stacked[1], with: stacked[0])
    model.group(stacked[2], with: stacked[0])
    model.selectInGroup(stacked[1])
    model.focus(work)
    var session = SpaceSession(model: model)
    let anchors: [WindowID: WindowAnchor] = [
      work: WindowAnchor(width: 1.0 / 3.0, height: nil),
      stacked[0]: WindowAnchor(width: nil, height: 0.123456789012345),  // inactive
      stacked[1]: WindowAnchor(width: 2.0 / 3.0, height: 0.987654321098765),  // active
      stacked[2]: WindowAnchor(width: 0.318309886183790, height: 0.271828182845904),  // inactive
      loose: WindowAnchor(width: 0.141592653589793, height: nil),
    ]
    session.anchors = anchors
    for id in stacked + [loose] {
      _ = try session.concealer.conceal(id, screens: screens, client: client).get()
    }
    func save() -> Bool { session.save(to: desktop) }
    #expect(save())

    var quit = Recovery()
    switch exit {
    case .clean:
      let held = quit.revealAll(
        live: { _ in true }, now: 0, concealer: &session.concealer, unminimizable: { _ in true },
        screens: screens, client: client)
      #expect(held.isEmpty)
      #expect(save())
    case .update:
      let held = quit.revealForUpdate(
        live: { _ in true }, now: 0, concealer: &session.concealer, unminimizable: { _ in true },
        screens: screens, client: client)
      #expect(held.isEmpty)
      #expect(save())
    case .crash:
      for id in stacked + [loose] {
        #expect(client.frames[id] != home[id])
      }
    }
    if exit != .crash { #expect(client.frames == home) }

    let saved = try desktop.store.load()
    #expect(saved.hidden.isEmpty == (exit != .crash))
    var restored = Recovery(saved)
    var relaunched = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    if let shown = restored.shown { relaunched.model.focusSpace(shown) }
    let delta = WindowDelta(added: all.reversed())
    relaunched.apply(delta, decisions: adopting(delta), fixed: [], recovery: &restored, key: key)
    #expect(relaunched.anchors == anchors)
    var next = SpaceModel(names: ["Work", "Home"])
    var recovery = Recovery(saved)
    if let shown = recovery.shown { next.focusSpace(shown) }
    for id in all.reversed() {
      #expect(recovery.place(id, key: key(id), in: &next))
    }
    #expect(next.spaces.map(\.windows) == model.spaces.map(\.windows))
    #expect(next.spaces.map(\.stackGroups) == model.spaces.map(\.stackGroups))
    #expect(next.space(two)?.stackGroups.first?.active == stacked[1])

    var fresh = Concealer()
    let held = recovery.revealAll(
      live: { _ in true }, now: 1, concealer: &fresh, unminimizable: { _ in true },
      screens: screens, client: client)
    #expect(held.isEmpty)
    #expect(client.frames == home)
  }

  /// One logical member, however many hosts the tab bar has had: the file names its current
  /// host, and the next launch (which lists that host first) finds the same stack.
  @Test func aNativeTabIsOneMemberSavedUnderItsCurrentHost() throws {
    let (a, b, other) = (w(10, 41), w(10, 42), w(10, 43))
    var routes = NativeTabRouting<String>(pid: 10)
    var session = SpaceSession(model: SpaceModel(names: ["Work"]))
    var recovery = Recovery()
    let desktop = TestDesktop(ScriptedClient([:]), screens: screens)
    desktop.recoveryHost = { routes.recoveryTarget(of: $0) }
    func identity(_ id: WindowID) -> WindowKey? { routes.recoveryTarget(of: id).map(key) }
    func list(_ hosts: [WindowID]) {
      let delta = routes.reconcile(listed: hosts, alive: [a, b, other]) {
        $0 == other ? nil : "bar"
      }.delta
      session.apply(
        delta, decisions: adopting(delta), fixed: [], recovery: &recovery, key: identity)
    }
    list([a, other])
    session.model.group(other, with: a)
    session.model.selectInGroup(a)
    list([b, other])  // the bar's host changes; the tile stays `a`
    #expect(session.model.spaces[0].windows == [a, other])
    let tab = WindowAnchor(width: 0.333333333333333, height: 0.777777777777777)
    let sibling = WindowAnchor(width: nil, height: 0.123456789012345)
    session.anchors = [a: tab, other: sibling]

    #expect(session.save(to: desktop))
    let state = try #require(desktop.written.last)
    #expect(state.spaces.first?.windows == [key(b), key(other)])

    var relaunched = NativeTabRouting<String>(pid: 10)
    var next = SpaceSession(model: SpaceModel(names: ["Work"]))
    var restored = Recovery(state)
    let delta = relaunched.reconcile(listed: [b, other], alive: [b, other]) {
      $0 == other ? nil : "bar"
    }.delta
    next.apply(delta, decisions: adopting(delta), fixed: [], recovery: &restored) {
      relaunched.recoveryTarget(of: $0).map(key)
    }
    let group = try #require(next.model.spaces[0].stackGroups.first)
    #expect(next.model.spaces[0].windows == [b, other])
    #expect(group.members == [b, other] && group.active == b)
    #expect(next.anchors == [b: tab, other: sibling])
  }
}
