import BallastCore
import CoreGraphics
import Testing

private let drag = WindowID(pid: 10, number: 1)
private let stay = WindowID(pid: 10, number: 2)
private let hidden = WindowID(pid: 10, number: 3)
private let overflow = WindowID(pid: 10, number: 4)
private let safari = WindowID(pid: 20, number: 1)
private let notes = WindowID(pid: 30, number: 1)
private let float = WindowID(pid: 40, number: 1)
private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

private let first = WindowID(pid: 10, number: 5)
private let eligible = [first, safari, overflow, float, notes]

private func makeModel(dragFloating: Bool = false) -> (SpaceModel, SpaceID, SpaceID) {
  var model = SpaceModel(names: ["Source", "Destination"])
  let (a, b) = (model.spaceOrder[0], model.spaceOrder[1])
  model.adopt(drag, into: a, floating: dragFloating)
  model.adopt(stay, into: a)
  model.adopt(first, into: b)
  model.adopt(hidden, into: b)
  model.adopt(safari, into: b)
  model.adopt(overflow, into: b)
  model.adopt(float, into: b, floating: true)
  model.adopt(notes, into: b)
  model.focus(safari)
  model.focus(stay)
  return (model, a, b)
}

private func input(_ windows: [WindowID] = eligible) -> LayoutInput {
  LayoutInput(
    bounds: bounds, windows: windows,
    frames: [
      float: CGRect(x: 100, y: 100, width: 300, height: 200),
      drag: CGRect(x: 50, y: 60, width: 200, height: 100),
    ])
}

private func miniature(
  _ model: SpaceModel, _ to: SpaceID, _ layout: LayoutName = .stack,
  windows: [WindowID] = eligible, dragging: WindowID = drag
) -> SpaceMiniature? {
  SpaceMiniature(
    model: model, dragging: dragging, to: to, state: SpaceLayoutState(layout: layout),
    input: input(windows))
}

@Suite struct SpaceProjectionTests {
  @Test func guttersUseDestinationSizingAndFullOrderOnAnotherDisplay() throws {
    let (model, _, b) = makeModel()
    var layout = LayoutInput(
      bounds: CGRect(x: -1600, y: -120, width: 1240, height: 880),
      reserved: EdgeInsets(top: 40), gap: 20, windows: [first, safari, notes])
    layout.preferences.stackPrimaryRight = true
    let state = SpaceLayoutState(layout: .stack, primaryRatio: 0.6)
    let original = try #require(
      SpaceMiniature(model: model, dragging: drag, to: b, state: state, input: layout))
    // The 1200 × 800 work area has dividers at x = 472...492 and y = 390...410.
    let panel = CGRect(x: 400, y: 100, width: 300, height: 200)
    func hit(_ x: CGFloat, _ y: CGFloat) -> SpaceMiniature.Target? {
      original.target(at: CGPoint(x: x, y: y), in: panel)
    }
    #expect(hit(460, 150) == .exchange(safari))
    #expect(hit(610, 200) == .exchange(first))
    #expect(hit(519, 150) == .after(first))
    #expect(hit(460, 200) == .after(safari))
    let target = try #require(hit(520, 200))
    #expect(target == .after(first))
    let result = try #require(original.project(target))
    #expect(result.destination.windows == [first, drag, hidden, safari, overflow, float, notes])
    layout.windows = [first, drag, safari, notes]
    let expected = StackLayout.arrange(layout, primaryRatio: 0.6)
    #expect(result.preview == SpaceSummary.preview(expected, focus: drag))
  }

  @Test func oneExposedTileHasEdgesCenterAndBackground() throws {
    let (model, _, b) = makeModel()
    var layout = input([first, safari, notes])
    layout.preferences.monocleWidth = 80
    layout.preferences.monocleHeight = 80
    let original = try #require(
      SpaceMiniature(
        model: model, dragging: drag, to: b, state: .init(layout: .monocle), input: layout))
    func hit(_ x: CGFloat, _ y: CGFloat = 400) -> SpaceMiniature.Target? {
      original.target(at: CGPoint(x: x, y: y), in: bounds)
    }
    #expect(hit(-1) == nil)
    #expect(hit(1000) == nil)
    #expect(hit(500, 800) == nil)
    #expect(hit(0) == .append)
    #expect(hit(100) == .before(safari))
    #expect(hit(500, 81) == .before(safari))
    #expect(hit(500) == .exchange(safari))
    #expect(hit(500, 719) == .after(safari))
    #expect(hit(899) == .after(safari))
    #expect(hit(900) == .append)
    #expect(original.project(.exchange(first)) == nil)
    let result = try #require(original.project(.exchange(safari)))
    #expect(result.destination.windows == [first, hidden, drag, overflow, float, notes])
    #expect(result.preview == [WindowFrame(drag, CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))])
  }

  @Test func stackGutterInsertsFromItsFirstPointUpToTheNextTile() throws {
    var model = SpaceModel(names: ["Source", "Destination"])
    let destination = model.spaceOrder[1]
    model.adopt(drag)
    model.adopt(first, into: destination)
    model.adopt(safari, into: destination)
    let layout = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1280, height: 800), gap: 8, outerGap: 0,
      windows: [first, safari])
    let original = try #require(
      SpaceMiniature(
        model: model, dragging: drag, to: destination, state: .init(layout: .stack), input: layout))
    let panel = CGRect(x: 0, y: 0, width: 320, height: 200)
    // The gutter spans 159..<161; the right tile owns 161.
    for x in 158...161 {
      let target = try #require(original.target(at: CGPoint(x: x, y: 100), in: panel))
      #expect(target == (x == 161 ? .before(safari) : .after(first)))
      #expect(original.project(target)?.destination.windows == [first, drag, safari])
    }
  }

  @Test(arguments: [LayoutName.stack, .bsp, .grid])
  func threeTileGuttersEndAtTheNextColumnAndRow(_ layout: LayoutName) throws {
    var model = SpaceModel(names: ["Source", "Destination"])
    let destination = model.spaceOrder[1]
    let tiles = [first, stay, hidden]
    model.adopt(drag)
    for tile in tiles { model.adopt(tile, into: destination) }
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1280, height: 800), gap: 8, outerGap: 0, windows: tiles)
    input.preferences.gridColumns = 2
    input.preferences.gridStretchLastRow = false
    let original = try #require(
      SpaceMiniature(
        model: model, dragging: drag, to: destination, state: .init(layout: layout), input: input))
    let panel = CGRect(x: 0, y: 0, width: 320, height: 200)
    func check(_ x: Int, _ y: Int, _ expected: SpaceMiniature.Target, _ order: [WindowID]) throws {
      let target = try #require(original.target(at: CGPoint(x: x, y: y), in: panel))
      #expect(target == expected)
      #expect(original.project(target)?.destination.windows == order)
    }

    // The column gap spans 159..<161 and the row gap spans 99..<101.
    try check(159, 50, .after(first), [first, drag, stay, hidden])
    try check(160, 100, .after(first), [first, drag, stay, hidden])
    if layout == .grid {
      try check(161, 100, .append, tiles + [drag])
      try check(160, 101, .append, tiles + [drag])
      try check(161, 101, .append, tiles + [drag])
    } else {
      try check(161, 99, .after(stay), [first, stay, drag, hidden])
      try check(161, 100, .after(stay), [first, stay, drag, hidden])
      try check(162, 100, .after(stay), [first, stay, drag, hidden])
      try check(161, 101, .before(hidden), [first, stay, drag, hidden])
    }
  }

  @Test func emptyGridCellAppendsAfterTrailingHiddenMember() throws {
    var model = SpaceModel(names: ["Source", "Destination"])
    let destination = model.spaceOrder[1]
    let tiles = (1...5).map { WindowID(pid: 71, number: $0) }
    let absent = WindowID(pid: 71, number: 9)
    let incoming = WindowID(pid: 71, number: 10)
    model.adopt(incoming)
    for id in tiles + [absent] { model.adopt(id, into: destination) }
    var layout = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1280, height: 800), gap: 16, outerGap: 0, windows: tiles)
    layout.preferences.gridColumns = 3
    layout.preferences.gridStretchLastRow = false
    let original = try #require(
      SpaceMiniature(
        model: model, dragging: incoming, to: destination, state: .init(layout: .grid),
        input: layout))
    let panel = CGRect(x: 0, y: 0, width: 320, height: 200)
    // Tile 5 spans 108..<212. Dropping after it is distinct from appending after 9.
    for x in 211...213 {
      let target = try #require(original.target(at: CGPoint(x: x, y: 150), in: panel))
      #expect(target == (x == 211 ? .after(tiles[4]) : .append))
      let tail = x == 211 ? [incoming, absent] : [absent, incoming]
      #expect(original.project(target)?.destination.windows == tiles + tail)
    }
  }

  @Test func zeroGapBoundariesAreHalfOpen() throws {
    let (model, _, b) = makeModel()
    let original = try #require(miniature(model, b, windows: [first, safari]))
    func hit(_ x: CGFloat) -> SpaceMiniature.Target? {
      original.target(at: CGPoint(x: x, y: 400), in: bounds)
    }
    #expect(hit(124) == .before(first))
    #expect(hit(125) == .exchange(first))
    #expect(hit(375) == .after(first))
    #expect(hit(499) == .after(first))
    #expect(hit(500) == .before(safari))
    #expect(original.target(at: .zero, in: .zero) == nil)
  }

  @Test func coveringFloatAndFloatingLayoutNeverExchange() throws {
    let (model, _, b) = makeModel()
    let point = CGPoint(x: 250, y: 250)
    let stack = try #require(miniature(model, b))
    #expect(stack.target(at: point, in: bounds) == .append)
    let floating = try #require(miniature(model, b, .floating))
    #expect(floating.target(at: CGPoint(x: 500, y: 400), in: bounds) == .append)
    #expect(floating.project(.exchange(first)) == nil)
    #expect(floating.project(.append)?.destination.windows == model.space(b)!.windows + [drag])
  }

  @Test func exchangeProjectionKeepsTheAnchorsTrackSizing() throws {
    let (model, _, b) = makeModel()
    let members = [first, safari, notes]
    let layout = input(members)
    var state = SpaceLayoutState(layout: .track)
    let grouped = TrackLayout.group(state.trackSizing, layout, window: safari, toward: .previous)
    state.setTrackSizing(
      TrackLayout.resize(grouped.sizing, layout, window: first, axis: .rows, by: 80))
    let original = try #require(
      SpaceMiniature(model: model, dragging: drag, to: b, state: state, input: layout))
    let result = try #require(original.project(.exchange(first)))
    // `first` leaves its place at track position 0 and `drag` inherits the resized slot.
    func frame(_ id: WindowID, _ frames: [WindowFrame]) -> CGRect? {
      frames.first { $0.window == id }?.frame
    }
    #expect(frame(drag, result.preview) == frame(first, original.preview))
    #expect(frame(safari, result.preview) == frame(safari, original.preview))
  }

  @Test func everyOperationProjectsFullOrdersAndReflowsOnlyEligibleMembers() throws {
    let (model, a, b) = makeModel()
    let snapshot = model
    let original = try #require(miniature(model, b))
    let cases: [(SpaceMiniature.Target, [WindowID], [WindowID])] = [
      (.before(safari), [first, hidden, drag, safari, overflow, float, notes], [stay]),
      (.after(first), [first, drag, hidden, safari, overflow, float, notes], [stay]),
      (.append, [first, hidden, safari, overflow, float, notes, drag], [stay]),
      (.exchange(safari), [first, hidden, drag, overflow, float, notes], [safari, stay]),
    ]
    for (target, destination, source) in cases {
      let result = try #require(original.project(target))
      #expect(result.destination.windows == destination)
      #expect(result.source.windows == source)
      #expect(result.source.id == a && result.destination.id == b)
      #expect(result.destination.floating == [float])
      var expected = input(destination.filter { $0 != hidden })
      expected.floating = [float]
      #expect(result.preview == SpaceSummary.preview(StackLayout.arrange(expected), focus: drag))
    }
    #expect(model == snapshot)
    #expect(model.focusTarget == stay)
  }

  @Test func overflowRemainsInOrderButCannotBeTargetedUntilExposed() throws {
    let (originalModel, _, b) = makeModel()
    var model = originalModel
    var layout = input()
    layout.minimums[overflow] = CGSize(width: 1200, height: 800)
    func current() throws -> SpaceMiniature {
      try #require(
        SpaceMiniature(model: model, dragging: drag, to: b, state: .init(), input: layout))
    }
    let original = try current()
    #expect(original.project(.exchange(overflow)) == nil)
    let result = try #require(original.project(.before(notes)))
    #expect(result.destination.windows == [first, hidden, safari, overflow, float, drag, notes])
    #expect(result.preview.map(\.window) == [first, safari, drag, notes, float])
    model.focus(overflow)
    let raised = try current()
    #expect(raised.target(at: CGPoint(x: 500, y: 400), in: bounds) == .exchange(overflow))
    let exchanged = try #require(raised.project(.exchange(overflow)))
    #expect(exchanged.destination.windows == [first, hidden, safari, drag, float, notes])
    #expect(exchanged.source.windows == [overflow, stay])
  }

  @Test func floatsOnlyAppendAndKeepFloating() throws {
    let (model, _, b) = makeModel(dragFloating: true)
    let original = try #require(miniature(model, b))
    #expect(original.target(at: CGPoint(x: 750, y: 400), in: bounds) == .append)
    let result = try #require(original.project(.append))
    #expect(result.destination.windows.last == drag)
    #expect(result.destination.floating == [drag, float])
    #expect(result.source.floating.isEmpty)
    let frame = CGRect(x: 0.05, y: 0.075, width: 0.2, height: 0.125)
    #expect(result.preview.last == WindowFrame(drag, frame))
    for target in [SpaceMiniature.Target.before(safari), .after(safari), .exchange(safari)] {
      #expect(original.project(target) == nil)
    }
  }

  @Test func emptyDestinationAcceptsAppend() throws {
    var model = SpaceModel(names: ["Source", "Destination"])
    model.adopt(drag)
    let original = try #require(miniature(model, model.spaceOrder[1], windows: []))
    #expect(original.target(at: .zero, in: bounds) == .append)
    let result = try #require(original.project(.append))
    #expect(result.source.windows.isEmpty)
    #expect(result.destination.windows == [drag])
    #expect(result.preview == [WindowFrame(drag, CGRect(x: 0, y: 0, width: 1, height: 1))])
  }

  @Test func unusableEligibilityIsRejected() {
    let (model, a, b) = makeModel()
    func make(_ to: SpaceID, _ windows: [WindowID], _ dragging: WindowID = drag) -> Bool {
      miniature(model, to, windows: windows, dragging: dragging) != nil
    }
    #expect(make(b, eligible))
    #expect(!make(b, eligible + [WindowID(pid: 99, number: 1)]))  // unknown
    #expect(!make(b, eligible + [stay]))  // belongs to another Space
    #expect(!make(b, [first, safari, safari]))  // duplicate
    #expect(!make(b, [safari, first]))  // out of Space order
    #expect(!make(b, eligible + [drag]))  // the dragged window is not a destination member
    #expect(!make(a, []))  // self-drop
    #expect(!make(SpaceModel(names: ["A", "B", "C"]).spaceOrder[2], eligible))  // unknown Space
    #expect(!make(b, eligible, WindowID(pid: 99, number: 1)))  // dragging an untracked window
  }

  @Test func missingFloatingOrIneligibleAnchorsFail() throws {
    let (model, _, b) = makeModel()
    let original = try #require(miniature(model, b))
    for target in [
      SpaceMiniature.Target.before(WindowID(pid: 99, number: 1)), .after(float), .exchange(float),
      .before(hidden), .exchange(hidden), .after(stay), .exchange(drag),
    ] {
      #expect(original.project(target) == nil)
    }
  }
}
