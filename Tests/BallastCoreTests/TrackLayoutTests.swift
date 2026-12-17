import BallastCore
import CoreGraphics
import Testing

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let external = CGRect(x: 0, y: 0, width: 2560, height: 1440)

/// One Space of `count` windows, its Track sizing, and the operations the app would run.
private struct Fixture {
  var model = SpaceModel(names: ["Main", "Other"])
  let id: SpaceID
  let w: [WindowID]
  var sizing: TrackLayout.Sizing
  var bounds = laptop
  var gap: CGFloat = 0
  var minimums: [WindowID: CGSize] = [:]
  var preferences = LayoutPreferences()

  init(_ count: Int, orientation: TrackLayout.Axis = .columns) {
    id = model.focusedSpace
    w = (0..<count).map { WindowID(pid: 400, number: $0) }
    for window in w { model.adopt(window) }
    sizing = TrackLayout.Sizing(orientation: orientation)
  }

  var input: LayoutInput {
    let space = model.space(id)!
    return LayoutInput(
      bounds: bounds, gap: gap, windows: space.windows, floating: space.floating,
      minimums: minimums, preferences: preferences)
  }

  var groups: [[WindowID]] {
    sizing.matched(to: input.tiled, groupSize: preferences.trackGroupSize).groups(input.tiled)
  }

  /// The tracks as window numbers.
  var numbers: [[Int]] { groups.map { $0.map(\.number) } }

  /// Applies a Track change the way the app would: reorder the model, keep the sizing.
  mutating func apply(_ change: TrackLayout.Change, _ window: WindowID) -> Int? {
    if let p = change.position { model.reorder(window, to: p) }
    sizing = change.sizing
    return change.position
  }

  @discardableResult
  mutating func group(_ i: Int, _ direction: TrackLayout.Direction) -> Int? {
    apply(TrackLayout.group(sizing, input, window: w[i], toward: direction), w[i])
  }

  @discardableResult
  mutating func split(_ i: Int) -> Int? {
    apply(TrackLayout.split(sizing, input, window: w[i]), w[i])
  }

  mutating func resize(
    _ i: Int, _ axis: TrackLayout.Axis, by delta: CGFloat, edge: ResizeEdge? = nil
  ) {
    sizing = TrackLayout.resize(sizing, input, window: w[i], axis: axis, by: delta, edge: edge)
  }

  @discardableResult
  func arrange(sourceLocation: SourceLocation = #_sourceLocation) -> Arrangement {
    let input = input
    let result = TrackLayout.arrange(input, sizing: sizing)
    expectUsable(result, input, sourceLocation: sourceLocation)
    #expect(
      groups.flatMap { $0 } == input.tiled, "tracks are not the Space order",
      sourceLocation: sourceLocation)
    return result
  }

  func frame(_ i: Int) -> CGRect? { arrange().frame(revealing: w[i]) }
}

@Suite struct TrackLayoutTests {
  @Test func groupingAndSplittingMoveBoundaries() {
    var f = Fixture(4)
    #expect(f.numbers == [[0], [1], [2], [3]], "every window starts as its own track")
    let start = f.arrange()
    #expect(start.tiles.map(\.frame.width) == [360, 360, 360, 360])

    #expect(f.group(1, .previous) == nil, "a track's first window groups without moving")
    #expect(f.numbers == [[0, 1], [2], [3]])
    #expect(f.frame(0) == CGRect(x: 0, y: 0, width: 480, height: 450))
    #expect(f.frame(1) == CGRect(x: 0, y: 450, width: 480, height: 450))
    #expect(f.frame(2) == CGRect(x: 480, y: 0, width: 480, height: 900))

    // Outer tracks have no neighbour on that side.
    let before = f.sizing
    #expect(f.group(0, .previous) == nil && f.group(3, .next) == nil)
    #expect(f.sizing == before)

    f.group(2, .previous)
    #expect(f.numbers == [[0, 1, 2], [3]], "the emptied track disappears")
    #expect(f.frame(3) == CGRect(x: 720, y: 0, width: 720, height: 900))

    // A middle window has to cross the rest of its track to reach the next one.
    #expect(f.group(1, .next) == 2)
    #expect(f.model.space(f.id)!.windows == [f.w[0], f.w[2], f.w[1], f.w[3]])
    #expect(f.numbers == [[0, 2], [1, 3]])

    #expect(f.split(2) == nil, "a track's last window splits out after it")
    #expect(f.numbers == [[0], [2], [1, 3]])
    #expect(f.split(1) == nil, "a track's first window splits out before it")
    #expect(f.numbers == [[0], [2], [1], [3]])
    #expect(f.split(1) == nil && f.numbers == [[0], [2], [1], [3]], "already alone")
    #expect(f.arrange().tiles.map(\.frame) == start.tiles.map(\.frame))

    // A middle window splits out after its track.
    var g = Fixture(3)
    g.group(1, .previous)
    g.group(2, .previous)
    #expect(g.split(1) == 2)
    #expect(g.numbers == [[0, 2], [1]])
    g.arrange()
  }

  @Test func resizeMovesTrackBoundariesAndSharesWithinMinimums() {
    var f = Fixture(3)
    f.minimums = [f.w[2]: CGSize(width: 600, height: 100)]
    f.group(1, .previous)
    f.resize(0, .columns, by: 1000)
    #expect(f.frame(0)?.width == 840)
    #expect(f.frame(1)?.width == 840, "a track resizes as one")
    #expect(f.frame(2)?.width == 600)
    // The last track grows by moving the boundary before it, down to track 0's minimum.
    f.resize(2, .columns, by: 5000)
    #expect(f.frame(0)?.width == LayoutGeometry.minimumTile.width)
    // Within a track: the last window grows by moving the divider before it.
    f.resize(1, .rows, by: 100)
    #expect(f.frame(0)?.height == 350)
    #expect(f.frame(1)?.height == 550)
    let alone = f.sizing
    f.resize(2, .rows, by: 50)
    #expect(f.sizing == alone, "a window alone in its track has no divider across it")

    for orientation: TrackLayout.Axis in [.columns, .rows] {
      var r = Fixture(5, orientation: orientation)
      r.gap = 8
      r.group(1, .previous)
      r.group(4, .previous)
      let first = r.arrange()
      let sizing = r.sizing
      for i in 0..<5 {
        for axis: TrackLayout.Axis in [.columns, .rows] {
          for edge: ResizeEdge? in [nil, .leading, .trailing] {
            r.sizing = sizing
            r.resize(i, axis, by: 0, edge: edge)
            #expect(r.arrange() == first)
            r.resize(i, axis, by: 37, edge: edge)
            r.resize(i, axis, by: -37, edge: edge)
            #expect(r.arrange() == first, "grow then shrink must come back exactly")
          }
        }
      }
    }
  }

  @Test func edgeResizeMovesOnlyThatBoundaryWithinMinimums() {
    var f = Fixture(3)
    f.minimums = [f.w[0]: CGSize(width: 400, height: 100)]
    f.resize(1, .columns, by: 1000, edge: .leading)
    #expect(f.arrange().tiles.map(\.frame.width) == [400, 560, 480])
    f.resize(1, .columns, by: -1000, edge: .leading)
    #expect(f.arrange().tiles.map(\.frame.width) == [920, 40, 480])
    let tracks = f.sizing
    f.resize(0, .columns, by: 50, edge: .leading)
    f.resize(2, .columns, by: 50, edge: .trailing)
    #expect(f.sizing == tracks, "an outer edge has no boundary to move")

    // Inside one track the slot's own edge moves, not its neighbour's.
    var g = Fixture(3)
    g.preferences.trackGroupSize = 3
    g.resize(1, .rows, by: 100, edge: .leading)
    #expect(g.arrange().tiles.map(\.frame.height) == [200, 400, 300])
    g.resize(1, .rows, by: -1000, edge: .trailing)
    #expect(g.arrange().tiles.map(\.frame.height) == [200, 40, 660])
    let slots = g.sizing
    g.resize(0, .rows, by: 50, edge: .leading)
    g.resize(2, .rows, by: 50, edge: .trailing)
    #expect(g.sizing == slots)
  }

  @Test func rowsOrientationStacksTracks() {
    var f = Fixture(3, orientation: .rows)
    f.group(1, .previous)
    #expect(f.frame(0) == CGRect(x: 0, y: 0, width: 720, height: 450))
    #expect(f.frame(1) == CGRect(x: 720, y: 0, width: 720, height: 450))
    #expect(f.frame(2) == CGRect(x: 0, y: 450, width: 1440, height: 450))
    f.resize(0, .rows, by: 100)
    #expect(f.frame(1)?.height == 550)
    f.resize(1, .columns, by: -120)
    #expect(f.frame(0)?.width == 840)
  }

  @Test func swapAcrossABoundaryExchangesPlaces() {
    var f = Fixture(4)
    f.group(1, .previous)
    f.group(3, .previous)
    f.resize(0, .columns, by: 200)
    let before = f.arrange()
    f.model.reorder(f.w[1], to: 2)
    #expect(f.numbers == [[0, 2], [1, 3]], "the boundary stays where it was")
    let after = f.arrange()
    #expect(after.frame(revealing: f.w[2]) == before.frame(revealing: f.w[1]))
    #expect(after.frame(revealing: f.w[1]) == before.frame(revealing: f.w[2]))
    #expect(after.frame(revealing: f.w[0]) == before.frame(revealing: f.w[0]))
    #expect(after.frame(revealing: f.w[3]) == before.frame(revealing: f.w[3]))
  }

  @Test func closingAtBoundariesKeepsTheOtherTracks() {
    var f = Fixture(5)
    f.group(1, .previous)
    f.group(4, .previous)
    #expect(f.numbers == [[0, 1], [2], [3, 4]])

    f.model.remove(f.w[2])
    #expect(f.numbers == [[0, 1], [3, 4]], "closing a track's last item removes the track")
    #expect(f.frame(3)?.width == 720)
    f.model.remove(f.w[3])
    #expect(f.numbers == [[0, 1], [4]], "the track's next window leads it")
    f.model.remove(f.w[1])
    #expect(f.numbers == [[0], [4]])
    f.arrange()

    // New windows: their own track at a boundary, inside a track they join it.
    let late = WindowID(pid: 401, number: 0)
    f.model.adopt(late)
    #expect(f.groups == [[f.w[0]], [f.w[4]], [late]])
    f.group(4, .previous)
    let inside = WindowID(pid: 401, number: 1)
    f.model.adopt(inside)
    f.model.reorder(inside, to: 1)
    #expect(f.groups == [[f.w[0], inside, f.w[4]], [late]])
    f.arrange()

    // Floating a window takes it out of its track; unfloating brings it back on its own.
    f.model.setFloating(late, true)
    #expect(f.groups == [[f.w[0], inside, f.w[4]]])
    f.arrange()
    for gone in [f.w[0], inside, f.w[4], late] { f.model.remove(gone) }
    #expect(f.groups.isEmpty)
    #expect(f.arrange().tiles.isEmpty)
  }

  @Test func constrainedTracksAndWindowsOverflow() {
    var f = Fixture(5)
    f.minimums = Dictionary(uniqueKeysWithValues: f.w.map { ($0, CGSize(width: 600, height: 500)) })
    var result = f.arrange()
    #expect(result.tiles.map(\.window) == Array(f.w[..<2]))
    #expect(result.overflow == Array(f.w[2...]))

    f.group(1, .previous)
    result = f.arrange()
    #expect(result.tiles.map(\.window) == [f.w[0], f.w[2]], "w1 cannot fit under w0")
    #expect(result.overflow == [f.w[1], f.w[3], f.w[4]])
    let sizing = f.sizing
    f.resize(1, .rows, by: 100)
    f.resize(4, .columns, by: 100)
    #expect(f.sizing == sizing, "overflowed windows have no boundary to move")
    f.resize(0, .columns, by: 1000)
    #expect(f.frame(2)?.width == 600, "on-screen minimums hold beside overflow")

    for bounds in [
      CGRect(x: 0, y: 0, width: 300, height: 200), CGRect(x: 0, y: 0, width: 200, height: 300),
    ] {
      for orientation: TrackLayout.Axis in [.columns, .rows] {
        var tiny = Fixture(9, orientation: orientation)
        tiny.bounds = bounds
        tiny.gap = 10
        tiny.group(1, .previous)
        tiny.group(2, .previous)
        tiny.group(6, .previous)
        tiny.model.setFloating(tiny.w[4], true)
        tiny.arrange()
      }
    }
  }

  @Test(arguments: [LayoutName.track, .grid])
  func absentSlotsKeepTheirTrackAndShares(_ layout: LayoutName) {
    var f = Fixture(3)
    f.group(1, .previous)
    f.resize(0, .columns, by: 432)
    f.resize(1, .rows, by: 90)
    let space = f.model.space(f.id)!
    var state = SpaceLayoutState(layout: .track)
    state.setTrackSizing(f.sizing)
    let before = state.arrange(f.input, in: space, focus: f.w[0])
    #expect(before.tiles.map(\.frame.width) == [1152, 1152, 288])
    #expect(before.tiles.map(\.frame.height) == [360, 540, 900])

    for missing in f.w {
      var input = f.input
      input.windows.removeAll { $0 == missing }
      state.select(layout)
      let away = state.arrange(input, in: space, focus: input.windows.first)
      #expect(away.tiles.map(\.window) == input.windows)
      #expect(state.trackSizing == f.sizing)
      state.select(.track)
      let back = state.arrange(f.input, in: space, focus: missing)
      #expect(state.trackSizing.groups(f.w) == [[f.w[0], f.w[1]], [f.w[2]]])
      #expect(back == before)
    }
  }

  @Test func resizingVisibleNeighboursSkipsAbsentTracksAndSlots() {
    var f = Fixture(5)
    f.group(2, .previous)
    f.group(3, .previous)
    let space = f.model.space(f.id)!
    var state = SpaceLayoutState(layout: .track)
    state.setTrackSizing(f.sizing)
    var input = f.input
    input.windows = [f.w[1], f.w[3], f.w[4]]
    let away = state.arrange(
      input, in: space, focus: f.w[1],
      adjust: { state, input in
        state.resize(f.w[1], axis: .columns, by: 90, in: &input)
        state.resize(f.w[1], axis: .rows, by: 90, in: &input)
      })
    #expect(away.tiles.map(\.frame.width) == [810, 810, 630])
    #expect(away.tiles.map(\.frame.height) == [540, 360, 900])
    let back = state.arrange(f.input, in: space, focus: f.w[1])
    #expect(back.tiles.map(\.frame.width) == [480, 540, 540, 540, 420])
    #expect(back.tiles.map(\.frame.height) == [900, 360, 300, 240, 900])
  }

  @Test(arguments: [false, true])
  func trackOrderAndSizingCommitTogether(split: Bool) throws {
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let key = LayoutKey(space: fixture.one, screen: desktop.screens[0].id)
    session.model.adopt(WindowID(pid: 10, number: 3), into: key.space)
    let space = try #require(session.model.space(key.space))
    let w = space.windows
    let input = LayoutInput(bounds: laptop, windows: w)
    var state = SpaceLayoutState(layout: .track)
    if split {
      state.setTrackSizing(
        TrackLayout.group(.init(), input, window: w[1], toward: .previous).sizing)
    }
    state.setTrackSizing(
      TrackLayout.group(state.trackSizing, input, window: w[2], toward: .previous).sizing)
    session.layoutStates[key] = state
    let tile = split ? w[1] : w[2]
    let pass = LayoutPass(
      space: space, screen: key.screen, layout: .track, state: state, input: input
    ) { state, input in
      let change =
        split
        ? TrackLayout.split(state.trackSizing, input, window: tile)
        : TrackLayout.group(state.trackSizing, input, window: tile, toward: .previous)
      state.setTrackSizing(change.sizing)
      if let position = change.position { input.moveTrackTile(tile, to: position) }
    }
    let order = [w[0], w[2], w[1]]
    #expect(pass.placed.map(\.window) == order)
    desktop.displaysChange = true
    let refused = session.place(pass, desktop: desktop) { _ in
      Issue.record("Applied refused pass")
    }
    #expect(refused == .failure(.notPrepared))
    #expect(session.model.space(key.space)?.windows == w)
    #expect(session.layoutStates[key] == state)

    desktop.displaysChange = false
    _ = try session.place(pass, desktop: desktop) { _ in }.get()
    #expect(session.model.space(key.space)?.windows == order)
    #expect(session.layoutStates[key]?.trackSizing.groups(order) == [[w[0], w[2]], [w[1]]])
  }

  @Test func splittingBesideAnAbsentSlotUsesTheFullOrder() {
    var f = Fixture(4)
    f.group(1, .previous)
    f.group(2, .previous)
    var input = f.input
    input.windows.remove(at: 2)
    var state = SpaceLayoutState(layout: .track)
    state.setTrackSizing(f.sizing)
    let space = f.model.space(f.id)!
    let tile = f.w[1]
    let away = state.arrange(
      input, in: space, focus: tile,
      adjust: { state, input in
        let change = TrackLayout.split(state.trackSizing, input, window: tile)
        state.setTrackSizing(change.sizing)
        guard let position = change.position else { return }
        let anchor = input.moveTrackTile(tile, to: position)
        f.model.reorderTile(tile, after: anchor)
      })
    #expect(away.tiles.map(\.window) == input.windows)
    #expect(f.input.windows == [f.w[0], f.w[2], tile, f.w[3]])
    #expect(state.trackSizing.groups(f.input.windows) == [[f.w[0], f.w[2]], [tile], [f.w[3]]])
  }

  @Test func closedSentAndFloatedWindowsLoseTheirSizingWhileGridShows() {
    var f = Fixture(5)
    f.group(1, .previous)
    f.group(3, .previous)
    var state = SpaceLayoutState(layout: .grid)
    state.setTrackSizing(f.sizing)
    var live = f.input
    state.select(.scrolling)
    for window in f.w { state.resize(window, axis: .columns, by: 90, in: &live) }
    state.select(.grid)
    f.model.remove(f.w[1])
    f.model.move(f.w[3], to: f.model.spaceOrder[1])
    f.model.setFloating(f.w[4], true)
    var input = f.input
    input.windows = [f.w[0]]
    _ = state.arrange(input, in: f.model.space(f.id)!, focus: f.w[0])
    #expect(state.trackSizing.tracks.map(\.shares.count) == [1, 1])
    #expect(Set(state.scrollSizing.widths.keys) == [f.w[0], f.w[2]])
  }

  @Test(arguments: [LayoutName.grid, .floating], [false, true])
  func retilingDropsOnlyTheFloatedWindowsSizing(_ layout: LayoutName, stacked: Bool) {
    var f = Fixture(4)
    let (a, b, c, d) = (f.w[0], f.w[1], f.w[2], f.w[3])
    f.group(1, .previous)
    if stacked { f.model.group(d, with: c) }
    f.model.focus(b)
    var state = SpaceLayoutState(layout: .scrolling)
    state.setTrackSizing(f.sizing)
    let before = state.arrange(
      f.input, in: f.model.space(f.id)!, focus: b,
      adjust: { state, input in
        state.resize(b, axis: .columns, by: 288, in: &input)
        state.resize(c, axis: .columns, by: 144, in: &input)
      })
    #expect(before.frame(revealing: b)?.width == 1008)
    #expect(state.trackSizing.tracks.first?.shares.count == 2)

    state.select(layout)
    _ = state.arrange(f.input, in: f.model.space(f.id)!, focus: b)
    for floating in [true, false] {
      let step = WindowActions.plan(.toggleFloat, model: &f.model, context: .init(layout: layout))
      #expect(step == .arrange)
      #expect(f.input.floating.contains(b) == floating)
      _ = state.arrange(f.input, in: f.model.space(f.id)!, focus: b)
    }

    state.select(.scrolling)
    let back = state.arrange(f.input, in: f.model.space(f.id)!, focus: b)
    #expect(back.frame(revealing: b)?.width == 720)
    #expect(back.frame(revealing: stacked ? d : c)?.width == 864)
    state.select(.track)
    let tracks = state.arrange(f.input, in: f.model.space(f.id)!, focus: b)
    #expect(tracks.tiles.map(\.window) == (stacked ? [a, b, d] : f.w))
    #expect(tracks.tiles.allSatisfy { $0.frame.height == laptop.height })
  }

  @Test func closedWindowCannotPassSizingToAReusedNumber() {
    var f = Fixture(3)
    f.group(1, .previous)
    var state = SpaceLayoutState(layout: .track)
    state.setTrackSizing(f.sizing)
    var live = f.input
    state.select(.scrolling)
    state.resize(f.w[1], axis: .columns, by: 90, in: &live)
    state.select(.track)
    var session = SpaceSession(model: f.model)
    let key = LayoutKey(space: f.id, screen: 1)
    session.layoutStates[key] = state
    session.remove(f.w[1])
    session.model.adopt(f.w[1], into: f.id)
    let saved = session.layoutStates[key]!
    #expect(saved.trackSizing.groups(f.w) == f.w.map { [$0] })
    #expect(saved.scrollSizing.widths.isEmpty)
  }

  @Test func setupAndLayoutChangesWhileGroupedResurrectNothing() {
    var f = Fixture(5)
    let (id, other) = (f.id, f.model.spaceOrder[1])
    let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
    let alone = DisplaySetup(hasBuiltIn: true, externalCount: 0)
    let saved: [DisplaySetup: SetupMapping] = [
      alone: SetupMapping(assignments: [
        f.id: SpaceAssignment(role: .builtIn, layout: .track),
        other: SpaceAssignment(role: .builtIn, layout: .stack),
      ]),
      docked: SetupMapping(assignments: [
        f.id: SpaceAssignment(role: .external(1), layout: .grid),
        other: SpaceAssignment(role: .builtIn, layout: .stack),
      ]),
    ]
    func resolved(_ setup: DisplaySetup, _ model: SpaceModel) -> ResolvedSpace {
      SpaceMapper.resolve(
        setup: setup, spaceOrder: model.spaceOrder, focused: model.focusedSpace,
        saved: saved[setup]
      ).spaces[id]!
    }

    var state = SpaceLayoutState(layout: resolved(alone, f.model).layout)
    #expect(state.layout == .track)
    f.group(1, .previous)
    f.group(3, .previous)
    state.setTrackSizing(f.sizing)
    #expect(f.numbers == [[0, 1], [2, 3], [4]])
    let grouped = state.arrange(f.input, focus: nil)
    #expect(grouped == f.arrange())

    // Docking keeps the groups; the bigger display only rescales them.
    state.select(resolved(docked, f.model).layout)
    #expect(state.layout == .grid)
    f.bounds = external
    expectUsable(state.arrange(f.input, focus: nil), f.input)

    // While Grid shows: one window closes, one leaves, one arrives, the leaver comes back.
    let fresh = WindowID(pid: 401, number: 0)
    f.model.remove(f.w[1])
    f.model.move(f.w[3], to: other)
    f.model.adopt(fresh, into: f.id)
    state.windowsChanged(f.input)
    f.model.move(f.w[3], to: f.id)
    state.windowsChanged(f.input)

    state.select(resolved(alone, f.model).layout)
    #expect(state.layout == .track)
    f.bounds = laptop
    f.sizing = state.trackSizing
    #expect(f.groups == [[f.w[0]], [f.w[2]], [f.w[4]], [fresh], [f.w[3]]])
    let back = state.arrange(f.input, focus: nil)
    expectUsable(back, f.input)
    #expect(back.tiles.map(\.window) == f.model.space(f.id)!.windows)
    #expect(!back.tiles.map(\.window).contains(f.w[1]), "a closed window stays gone")
  }

  @Test func groupSizeGroupsConsecutiveWindowsAndFollowsChanges() {
    var f = Fixture(5)
    f.preferences.trackGroupSize = 2
    #expect(f.numbers == [[0, 1], [2, 3], [4]])
    f.sizing = f.sizing.matched(to: f.input.tiled, groupSize: 2)

    f.model.adopt(WindowID(pid: 400, number: 5), into: f.id)
    #expect(f.numbers == [[0, 1], [2, 3], [4, 5]])
    f.sizing = f.sizing.matched(to: f.input.tiled, groupSize: 2)

    f.preferences.trackGroupSize = 3
    #expect(f.numbers == [[0, 1, 2], [3, 4, 5]])
    f.sizing = f.sizing.matched(to: f.input.tiled, groupSize: 3)
    f.preferences.trackGroupSize = 1
    #expect(f.numbers == [[0], [1], [2], [3], [4], [5]])
    f.preferences.trackGroupSize = 99
    #expect(f.numbers == [[0, 1, 2, 3, 4, 5]])
  }

  @Test func manualTracksSurviveRegroupingAndNewWindows() {
    var f = Fixture(5)
    f.preferences.trackGroupSize = 2
    f.split(1)
    #expect(f.numbers == [[0], [1], [2, 3], [4]])
    f.sizing = f.sizing.matched(to: f.input.tiled, groupSize: 2)
    #expect(f.numbers == [[0], [1], [2, 3], [4]], "split tracks are not regrouped")

    f.model.adopt(WindowID(pid: 400, number: 5), into: f.id)
    f.preferences.trackGroupSize = 3
    f.sizing = f.sizing.matched(to: f.input.tiled, groupSize: 3)
    #expect(f.numbers == [[0], [1], [2, 3, 4], [5]], "only unshaped tracks regroup")

    f.sizing = TrackLayout.Sizing()
    f.preferences.trackGroupSize = 2
    f.resize(2, .columns, by: 100)
    f.preferences.trackGroupSize = 1
    f.sizing = f.sizing.matched(to: f.input.tiled, groupSize: 1)
    #expect(f.numbers == [[0], [1], [2, 3], [4, 5]], "both sides of the divider stay grouped")
    #expect(f.frame(2)!.width > f.frame(4)!.width)
  }

  @Test func rotationKeepsGroups() {
    var f = Fixture(4)
    f.preferences.trackGroupSize = 2
    f.sizing = f.sizing.matched(to: f.input.tiled, groupSize: 2)
    f.sizing.orientation = .rows
    f.sizing = f.sizing.matched(to: f.input.tiled, groupSize: 2)
    #expect(f.numbers == [[0, 1], [2, 3]])
  }
}
