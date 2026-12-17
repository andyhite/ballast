import Foundation
import Testing

@testable import BallastCore

@Suite struct WindowAnchorRecoveryTests {
  private let a = WindowID(pid: 10, number: 1)
  private let b = WindowID(pid: 10, number: 2)
  private let c = WindowID(pid: 10, number: 3)
  private let empty = SpaceModel(names: ["Work", "Other"])
  private let late = WindowAnchor(width: 399 / 1001, height: 1)

  private func original() -> SpaceSession {
    var session = SpaceSession(model: empty)
    for id in [a, b, c] { session.model.adopt(id) }
    session.model.group(b, with: a)
    session.model.group(c, with: a)
    session.anchors = [
      a: WindowAnchor(width: 0.75, height: nil), b: WindowAnchor(width: 0.5, height: 0.25),
      c: late,
    ]
    return session
  }

  @Test(arguments: [LayoutName.stack, .bsp, .grid, .track])
  func mixedGroupRestoresBothAxesAfterRestartUnderPressure(_ layout: LayoutName) throws {
    let d = WindowID(pid: 10, number: 4)
    let windows = [a, b, c, d]
    var session = SpaceSession(model: empty)
    for id in windows { session.model.adopt(id) }
    let display = DisplayDescriptor(
      id: 20, isBuiltIn: false, frame: DisplayFrame(x: 0, y: 0, width: 1820, height: 1060))
    session.setup.displaysChanged([display], model: session.model, saved: [:])
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1820, height: 1060), reserved: EdgeInsets(top: 40),
      gap: 0, outerGap: 10, windows: windows, minimums: [c: CGSize(width: 40, height: 600)])
    input.preferences.gridColumns = 2
    let displaySize = input.bounds.size
    session.commit(
      LayoutPass(
        space: session.model.spaces[0], screen: 20, role: .external(1), layout: .grid,
        state: .init(), input: input))
    var tracker = WindowTracker()
    tracker.reconcile(pid: a.pid, listed: windows, alive: nil)
    for (id, axis) in [(b, WindowAnchor.Axes.width), (c, .height)] {
      let name = try #require(tracker.name(of: id))
      let captured = session.updateAnchor(of: name, preserving: axis, tracker: tracker)
      try #require(captured)
    }
    let saved = [
      b: WindowAnchor(width: 0.5, height: nil), c: WindowAnchor(width: nil, height: 0.6),
    ]
    #expect(session.anchors == saved)
    session.model.group(c, with: b)

    // Each layout puts the group beside a and above d, with one gap on each axis.
    input.gap = 10
    input.preferences.trackGroupSize = 2
    input.minimums = [a: CGSize(width: 700, height: 40), d: CGSize(width: 40, height: 350)]
    func place(compact: Bool) throws {
      input.bounds.size = compact ? CGSize(width: 1220, height: 660) : displaySize
      input.anchors = session.anchors
      var state = SpaceLayoutState(layout: layout)
      state.setTrackSizing(.init(orientation: .rows))
      for active in [b, c] {
        session.model.selectInGroup(active)
        let space = session.model.spaces[0]
        #expect(space.windows == windows)
        let pass = LayoutPass(
          space: space, screen: compact ? 1 : 20, role: .external(1), layout: layout,
          state: state, input: input)
        session.commit(pass)
        state = pass.state
        let frame =
          compact
          ? CGRect(x: 720, y: 50, width: 490, height: 240)
          : CGRect(x: 910, y: 50, width: 900, height: 600)
        #expect(pass.placed.map(\.window) == [a, active, d])
        #expect(pass.placed.contains(WindowFrame(active, frame)))
        let width = try #require(session.anchorOutcome(for: b)?.width)
        let height = try #require(session.anchorOutcome(for: c)?.height)
        #expect(width.requested == (compact ? 600 : 900) && width.length == frame.width)
        #expect(height.requested == (compact ? 360 : 600) && height.length == frame.height)
        #expect(width.constraint == (compact ? .shortage : nil))
        #expect(height.constraint == (compact ? .shortage : nil))
        #expect(session.anchors == saved)
      }
    }

    try place(compact: false)
    try place(compact: true)
    let desk = TestDesktop(ScriptedClient([:]), screens: [])
    try #require(session.save(to: desk))
    var recovery = Recovery(try desk.store.load())
    session = SpaceSession(model: empty)
    session.apply(
      WindowDelta(added: windows.reversed()), decisions: [:], fixed: [], recovery: &recovery,
      key: desk.key)
    try place(compact: true)
    try place(compact: false)
  }

  @Test(arguments: [false, true])
  func lateMembersRespectClearedAndChangedAxes(interrupted: Bool) throws {
    let desk = TestDesktop(ScriptedClient([:]), screens: [])
    try #require(original().save(to: desk))
    desk.carried = Recovery(try desk.store.load())
    var next = SpaceSession(model: empty)
    var tracker = WindowTracker()
    func list(_ windows: [WindowID]?) {
      let delta = tracker.reconcile(pid: a.pid, listed: windows, alive: nil)
      next.apply(delta, decisions: [:], fixed: [], recovery: &desk.carried, key: desk.key)
    }
    list([b, a])
    let first = try #require(tracker.name(of: a))
    let second = try #require(tracker.name(of: b))
    #expect(next.updateAnchor(of: first, preserving: [], tracker: tracker) == true)
    #expect(next.updateAnchor(of: second, preserving: .height, tracker: tracker) == true)
    list(nil)
    desk.carried.prune(started: { _ in nil }, alive: nil)
    let edited = WindowAnchor(width: nil, height: 0.25)
    #expect(next.anchors == [b: edited])
    if interrupted {
      try #require(next.save(to: desk))
      let moved = empty.spaceOrder[1]
      try desk.store.moveSpaces([empty.spaceOrder[0]: moved])
      next = SpaceSession(model: empty)
      desk.carried = Recovery(try desk.store.load())
      tracker = WindowTracker()
      list([a, b])
      #expect(next.model.spaceID(containing: a) == moved)
    }
    list([c, b, a])
    #expect(next.anchors == [b: edited, c: late])
    #expect(next.model.spaces.flatMap(\.stackGroups).first?.members == [a, b, c])
    try #require(next.save(to: desk))
    next = SpaceSession(model: empty)
    desk.carried = Recovery(try desk.store.load())
    tracker = WindowTracker()
    list([c, a, b])
    #expect(next.anchors == [b: edited, c: late])
  }

  @Test func partialIdentityReadAndReusedNumbersDoNotTransferShares() throws {
    let desk = TestDesktop(ScriptedClient([:]), screens: [])
    let session = original()
    try #require(session.save(to: desk))
    desk.unnameable = [a]
    #expect(!session.save(to: desk))
    desk.unnameable = []
    var recovery = Recovery(try desk.store.load())
    var next = SpaceSession(model: empty)
    var tracker = WindowTracker()
    let other = WindowID(pid: a.pid, number: 4)
    let delta = tracker.reconcile(pid: a.pid, listed: [a, other], alive: nil)
    next.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(next.anchors == [a: session.anchors[a]!])
    let replaced = tracker.reconcile(pid: a.pid, listed: [a, other], alive: nil, replaced: [a])
    next.apply(replaced, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    recovery.prune(started: { _ in nil }, alive: [a, c, other])
    let arrivals = tracker.reconcile(pid: a.pid, listed: [a, other, b, c], alive: nil)
    next.apply(arrivals, decisions: [:], fixed: [], recovery: &recovery) { id in
      WindowKey(pid: id.pid, started: id == c ? 2 : 1, number: id.number)
    }
    #expect(next.anchors.isEmpty)
    recovery.prune(started: { _ in 2 }, alive: nil)
    #expect(!recovery.leftover.holdsWindows)
    desk.carried = recovery
    try #require(next.save(to: desk))
    #expect(try desk.store.load().spaces.flatMap(\.anchors).isEmpty)
  }

  enum Damage: CaseIterable { case absent, wrongType, mixed }

  @Test(arguments: Damage.allCases)
  func optionalMetadataCannotBlockRevealOrStackRecovery(_ damage: Damage) throws {
    let home = CGRect(x: 50, y: 60, width: 400, height: 300)
    let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let screens = [ScreenArea(id: 1, frame: frame, visible: frame, primaryHeight: 800)]
    let desk = TestDesktop(ScriptedClient([a: home]), screens: screens)
    var session = original()
    session.anchors[b] = WindowAnchor(width: .infinity, height: .nan)
    _ = try session.concealer.conceal(a, screens: screens, client: desk.client).get()
    try #require(session.save(to: desk))
    let url = desk.store.url
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    var root = try #require(json as? [String: Any])
    var spaces = try #require(root["spaces"] as? [[String: Any]])
    let keys = try #require(spaces[0]["windows"] as? [Any])
    let records = try #require(spaces[0]["anchors"] as? [[String: Any]])
    #expect(records.map { Set($0.keys) } == [["window", "width"], ["window", "width", "height"]])
    switch damage {
    case .absent: spaces[0]["anchors"] = nil
    case .wrongType: spaces[0]["anchors"] = 7
    case .mixed:
      spaces[0]["anchors"] =
        [
          "bad", ["window": 8], ["window": keys[0], "width": 0, "height": -1],
          ["window": keys[0], "width": "NaN", "height": 1.1],
          ["window": keys[0], "width": "overflow"],
          ["window": keys[1], "width": "Infinity", "height": 0.25], records[1],
          ["window": keys[2], "width": 0.5],
        ] as [Any]
      spaces[1]["anchors"] = [records[0]]
    }
    root["spaces"] = spaces
    let data = try JSONSerialization.data(withJSONObject: root)
    let text = String(decoding: data, as: UTF8.self)
    try Data(text.replacingOccurrences(of: "\"overflow\"", with: "1e999").utf8).write(to: url)
    var saved = try desk.store.load()
    let revealed = saved.restoreHidden(screens: screens, started: { _ in 1 }, client: desk.client)
    #expect(revealed.map(\.id) == [a])
    #expect(desk.client.frames[a] == home)
    var next = SpaceSession(model: empty)
    var recovery = Recovery(saved)
    next.apply(
      WindowDelta(added: [c, b, a]), decisions: [:], fixed: [], recovery: &recovery,
      key: desk.key)
    #expect(next.model.spaces[0].stackGroups == session.model.spaces[0].stackGroups)
    let valid = [b: WindowAnchor(width: nil, height: 0.25), c: late]
    #expect(next.anchors == (damage == .mixed ? valid : [:]))
  }
}
