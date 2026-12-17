import CoreGraphics
import Testing

@testable import BallastCore

private let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let ids = (0..<5).map { WindowID(pid: 700, number: $0) }
private let target = ids[1]
private let other = ids[3]

private func model(grouped: Bool = true) -> SpaceModel {
  var model = SpaceModel(names: ["Main"])
  for id in ids where grouped || id != other { model.adopt(id) }
  model.focus(target)
  if grouped { model.group(other, with: target) }
  return model
}

/// The fixture desktop's first screen is the built-in display; any other is the first external.
private func role(of screen: UInt32) -> ScreenRole { screen == 1 ? .builtIn : .external(1) }

private func input(_ space: Space) -> LayoutInput {
  var input = LayoutInput(bounds: area, windows: space.windows, floating: space.floating)
  input.preferences.trackGroupSize = 2
  input.displayRight = true
  return input
}

private func pass(
  _ model: SpaceModel, _ layout: LayoutName, state: SpaceLayoutState = SpaceLayoutState(),
  adjust: (inout SpaceLayoutState, inout LayoutInput) -> Void = { _, _ in }
) -> LayoutPass {
  let space = model.spaces[0]
  return LayoutPass(
    space: space, screen: 1, role: .builtIn, layout: layout, state: state, input: input(space),
    adjust: adjust)
}

private func selecting(_ window: WindowID, in frames: [WindowFrame]) -> [WindowFrame] {
  frames.map { WindowFrame($0.window == target ? window : $0.window, $0.frame) }
}

@Suite struct StackGroupSlotTests {
  @Test(arguments: [LayoutName.stack, .grid, .bsp, .track, .scrolling, .monocle])
  func oneSlotInBothLiveAndHiddenLayouts(_ layout: LayoutName) {
    var grouped = model()
    let plain = model(grouped: false)
    let reference = pass(plain, layout)
    let preview = reference.state.preview(of: plain.spaces[0], input: input(plain.spaces[0]))
    var state = SpaceLayoutState()
    for active in [other, target] {
      grouped.selectInGroup(active)
      let space = grouped.spaces[0]
      let actual = pass(grouped, layout, state: state)
      #expect(space.windows == [ids[0], target, other, ids[2], ids[4]])
      #expect(actual.placed == selecting(active, in: reference.placed))
      #expect(actual.overflow == reference.overflow)
      #expect(actual.raised == (reference.raised == target ? active : reference.raised))
      #expect(actual.state.trackSizing == reference.state.trackSizing)
      #expect(actual.state.scrollSizing == reference.state.scrollSizing)
      let hidden = actual.state.preview(of: space, input: input(space))
      #expect(hidden == selecting(active, in: preview))
      if layout == .monocle { #expect(actual.placed.map(\.window) == [active]) }
      if layout == .track {
        #expect(actual.state.trackSizing.tracks.map { $0.shares.count } == [2, 2])
      }
      state = actual.state
    }
  }

  @Test func monocleUsesTheSelectionEvenWhenTheLastFocusedSiblingIsInactive() {
    var grouped = model()
    grouped.setFloating(ids[4], true)
    grouped.focus(ids[2])
    grouped.focus(other)
    grouped.focus(ids[4])
    grouped.selectInGroup(target)
    let shown = pass(grouped, .monocle)
    #expect(shown.raised == ids[4])
    #expect(shown.placed.map(\.window) == [target, ids[4]])
    #expect(shown.overflow == [ids[0], ids[2]])
  }

  @Test(arguments: [LayoutName.stack, .bsp, .track, .scrolling])
  func resizeAndMaximizeFollowTheSlotWithoutMovingNeighbors(_ layout: LayoutName) throws {
    var grouped = model()
    let initial = pass(grouped, layout)
    let resized = pass(grouped, layout, state: initial.state) { state, input in
      state.resize(other, axis: .columns, by: 70, in: &input)
    }
    let before = try #require(initial.placed.first { $0.window == other })
    let after = try #require(resized.placed.first { $0.window == other })
    #expect(after.frame.width == before.frame.width + 70)
    let enlarged = pass(grouped, layout, state: resized.state) { state, input in
      state.toggleMaximize(other, frame: input.frames[other])
    }
    #expect(enlarged.raised == other)
    #expect(enlarged.placed.contains(WindowFrame(other, area)))
    grouped.focus(target)
    let switched = pass(grouped, layout, state: enlarged.state)
    #expect(switched.raised == target)
    #expect(switched.placed.contains(WindowFrame(target, area)))
    let restored = pass(grouped, layout, state: switched.state) { state, _ in
      state.toggleMaximize(target)
    }
    #expect(restored.state == resized.state)
    #expect(selecting(other, in: restored.placed) == resized.placed)
    #expect(restored.overflow == resized.overflow)
    if layout == .scrolling {
      let screen = ScreenArea(id: 1, frame: area, visible: area, primaryHeight: area.height)
      #expect(switched.state.scrollSizing.anchor == target)
      #expect(Set(switched.state.scrollSizing.widths.keys) == [target])
      let slide = switched.slide(
        from: enlarged.state, current: [target: .zero], screen: screen, concealed: [:])
      #expect(slide == nil)
    }
  }

  @Test func crossingATrackBoundaryReordersOneIntactSlot() {
    var grouped = model()
    grouped.group(ids[4], with: ids[2])
    grouped.reorderTile(other, after: ids[2])
    #expect(grouped.spaces[0].windows == [ids[0], ids[2], ids[4], target, other])
    #expect(pass(grouped, .track).placed.map(\.window) == [ids[0], ids[4], other])
    #expect(grouped.focusTarget == other)
  }

  enum Departure: CaseIterable { case close, detach, float, replace, send }

  @Test(arguments: [LayoutName.track, .scrolling], Departure.allCases)
  func departingMemberKeepsTheSurvivorsSlot(_ layout: LayoutName, _ departure: Departure) throws {
    for count in 2...3 {
      for index in 0..<count {
        try checkDeparture(departure, layout: layout, count: count, index: index)
      }
    }
  }

  private func checkDeparture(
    _ departure: Departure, layout: LayoutName, count: Int, index: Int
  ) throws {
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let home = fixture.one
    let pair = try #require(session.model.space(home)?.windows)
    let members = count == 2 ? pair : pair + [ids[4]]
    let head = members[0]
    let leaving = members[index]
    let survivor = index == 0 ? members[1] : head
    let (peer, side) = (ids[2], ids[3])
    for id in [peer, side] + members.dropFirst(2) {
      session.model.adopt(id, into: home)
      desktop.client.frames[id] = desktop.client.frames[head]
    }
    for id in members.dropFirst() { session.model.group(id, with: head) }
    session.model.focus(leaving)
    let bounds = CGRect(x: 0, y: 0, width: 1600, height: 900)
    let screens = desktop.screens.map(\.id)
    let keys = screens.map { LayoutKey(space: home, role: role(of: $0)) }
    let space = try #require(session.model.space(home))
    for (key, screen) in zip(keys, screens) {
      session.layoutStates[key] = sizedState(
        space, key, screen, layout, bounds, head: head, joining: peer,
        by: key == keys[0] ? 300 : 100)
    }
    let before = session.layoutStates
    switch departure {
    case .close:
      session.remove(leaving)
    case .replace:
      var delta = WindowDelta()
      delta.replaced = [leaving]
      var recovery = Recovery()
      session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: desktop.key)
    case .detach, .float:
      let action: WindowAction = departure == .float ? .toggleFloat : .detachWindow(leaving)
      let (_, rollback) = fixture.begin(action, &session)
      let result = session.arrangeDetached(rollback: rollback, desktop: desktop)
      _ = try #require(result).get()
    case .send:
      let (_, rollback) = fixture.begin(.send(to: fixture.two, follow: false), &session)
      _ = try session.send(
        leaving, from: home, to: fixture.two, follow: false, rollback: rollback, desktop: desktop
      ).sent.get()
    }

    let current = try #require(session.model.space(home))
    let inserted = departure == .detach || departure == .replace
    let run = members.filter { $0 != leaving }
    let extra = inserted || departure == .float ? [leaving] : []
    #expect(current.windows == run + extra + [peer, side])
    let input = LayoutInput(bounds: bounds, windows: current.windows, floating: current.floating)
    for (key, screen) in zip(keys, screens) {
      let state = try #require(session.layoutStates[key])
      let pass = LayoutPass(
        space: current, screen: screen, role: key.role, layout: layout, state: state,
        input: input)
      if layout == .track {
        let old = try #require(before[key]?.trackSizing.tracks.first)
        let lane = try #require(pass.state.trackSizing.tracks.first)
        #expect(lane.width == old.width)
        #expect(lane.shares.first == old.shares.first)
        #expect(lane.shares.last == old.shares.last)
        let expected = inserted ? [survivor, leaving, peer] : [survivor, peer]
        #expect(pass.state.trackSizing.groups(expected + [side]) == [expected, [side]])
        if inserted {
          try #require(lane.shares.count == 3)
          #expect(lane.shares[1] != old.shares.first)
        }
      } else {
        let width = try #require(before[key]?.scrollSizing.widths[head])
        #expect(state.scrollSizing.widths == [survivor: width])
        if !inserted { #expect(state.scrollSizing.anchor == survivor) }
        let active = current.stackGroup(containing: survivor)?.active ?? survivor
        let tile = try #require(pass.placed.first { $0.window == active })
        #expect(tile.frame.width == (key == keys[0] ? 1100 : 900))
        if inserted {
          #expect(pass.placed.first { $0.window == leaving }?.frame.width == 800)
        }
      }
    }
  }

  private func sizedState(
    _ space: Space, _ key: LayoutKey, _ screen: UInt32, _ layout: LayoutName, _ bounds: CGRect,
    head: WindowID, joining: WindowID, by delta: CGFloat
  ) -> SpaceLayoutState {
    let input = LayoutInput(bounds: bounds, windows: space.windows)
    let pass = LayoutPass(
      space: space, screen: screen, role: key.role, layout: layout, state: .init(), input: input
    ) { state, input in
      if layout == .track {
        let change = TrackLayout.group(.init(), input, window: joining, toward: .previous)
        state.setTrackSizing(change.sizing)
        state.resize(head, axis: .rows, by: 90, in: &input)
      }
      state.resize(head, axis: .columns, by: delta, in: &input)
    }
    return pass.state
  }

  @Test(arguments: [LayoutName.track, .scrolling], [1, 2])
  func draggingBeforeAPeerKeepsTheSurvivorsSlot(layout: LayoutName, member: Int) throws {
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let home = fixture.one
    let screens = desktop.screens.map(\.id)
    let keys = screens.map { LayoutKey(space: home, role: role(of: $0)) }
    let ids = (1...4).map { WindowID(pid: 10, number: $0) }
    let (peer, head, other, side) = (ids[0], ids[1], ids[2], ids[3])
    let dragged = ids[member]
    let survivor = member == 1 ? other : head
    for id in [other, side] {
      session.model.adopt(id, into: home)
      desktop.client.frames[id] = desktop.client.frames[head]
    }
    session.model.group(other, with: head)
    session.model.focus(dragged)
    let bounds = CGRect(x: 0, y: 0, width: 1600, height: 900)
    let space = try #require(session.model.space(home))
    for (key, screen) in zip(keys, screens) {
      session.layoutStates[key] = sizedState(
        space, key, screen, layout, bounds, head: head, joining: head,
        by: key == keys[0] ? 300 : 100)
    }
    let drop = AppBar.drop(of: member, from: home, over: nil, at: -10, centers: [10, 30, 50, 70])
    guard case .reorder(let index) = drop else {
      Issue.record("Expected a reorder before the first window")
      return
    }
    var working = WorkingLayouts()
    let resolved = try #require(session.setup.current?.resolution.spaces[home])
    working.set(layout, for: home, resolved: resolved)

    func drag() throws -> TransitionResult {
      let (step, rollback) = session.beginAction(
        .reorder(dragged, to: index), context: .init(layout: layout), desktop: desktop)
      try #require(step == .arrange)
      let result = session.arrangeDetached(rollback: rollback, desktop: desktop, working: working)
      return try #require(result)
    }

    let (model, states) = (session.model, session.layoutStates)
    desktop.displaysChange = true
    #expect(try drag() == .failure(.notPrepared))
    #expect(session.model == model)
    #expect(session.layoutStates == states)
    desktop.displaysChange = false
    _ = try drag().get()

    let current = try #require(session.model.space(home))
    try #require(current.windows == [dragged, peer, survivor, side])
    try #require(current.stackGroups.isEmpty)
    for (key, screen) in zip(keys, screens) {
      let before = try #require(states[key])
      let state = try #require(session.layoutStates[key])
      let after = LayoutPass(
        space: current, screen: screen, role: key.role, layout: layout, state: state,
        input: LayoutInput(bounds: bounds, windows: current.windows))
      if layout == .track {
        let sizing = after.state.trackSizing
        #expect(sizing.groups(current.windows) == [[dragged], [peer, survivor], [side]])
        try #require(sizing.tracks.count == 3)
        #expect(sizing.tracks[1] == before.trackSizing.tracks[0])
      } else {
        let width = try #require(before.scrollSizing.widths[head])
        #expect(state.scrollSizing.widths == [survivor: width])
        #expect(after.placed.first { $0.window == dragged }?.frame.width == 800)
      }
    }
  }
}
