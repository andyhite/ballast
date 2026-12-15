import BallastCore
import CoreGraphics
import Testing

private let primary = WindowID(pid: 10, number: 1)
private let top = WindowID(pid: 20, number: 1)
private let bottom = WindowID(pid: 30, number: 1)
private let float = WindowID(pid: 40, number: 1)

/// Stack frames on a 1000×800 display: primary on the left, top and bottom in the column,
/// and a float over the primary's lower part.
private let frames = [
  WindowFrame(primary, CGRect(x: 0, y: 0, width: 500, height: 800)),
  WindowFrame(top, CGRect(x: 500, y: 0, width: 500, height: 400)),
  WindowFrame(bottom, CGRect(x: 500, y: 400, width: 500, height: 400)),
  WindowFrame(float, CGRect(x: 100, y: 600, width: 200, height: 150)),
]

/// Space One holds the four windows (float floating) and shows on the left display; Space
/// Two shows on the right display; Space Three on a display below and right, which no
/// heading reaches.
private func spaces() -> (SpaceModel, SpaceID, SpaceID, SpaceID) {
  var model = SpaceModel(names: ["One", "Two", "Three"])
  let (one, two, three) = (model.spaceOrder[0], model.spaceOrder[1], model.spaceOrder[2])
  for window in [primary, top, bottom, float] { model.adopt(window, into: one) }
  model.setFloating(float, true)
  model.focus(top)
  return (model, one, two, three)
}

private func catalog(_ name: String) -> WindowAction { ShortcutAction.named(name)!.action }

@Suite struct DragTests {
  let model: SpaceModel
  let one, two, three: SpaceID

  init() { (model, one, two, three) = spaces() }

  var displays: [(SpaceID, CGRect)] {
    [
      (one, CGRect(x: 0, y: 0, width: 1000, height: 800)),
      (two, CGRect(x: 1000, y: 0, width: 1000, height: 800)),
      (three, CGRect(x: 2000, y: 800, width: 1000, height: 800)),
    ]
  }
  var bar: [(SpaceID, CGRect)] {
    [
      (one, CGRect(x: 10, y: 30, width: 40, height: 20)),
      (two, CGRect(x: 60, y: 30, width: 40, height: 20)),
    ]
  }

  func drop(
    _ window: WindowID, by offset: CGPoint = .zero, grow: CGSize = .zero, at pointer: CGPoint,
    floating: Bool = false
  ) -> DragOutcome {
    let start = frames.first { $0.window == window }!.frame
    let end = CGRect(
      x: start.minX + offset.x, y: start.minY + offset.y, width: start.width + grow.width,
      height: start.height + grow.height)
    return WindowDrag(window: window, start: start, end: end, pointer: pointer).resolve(
      space: one, frames: frames, floats: [float], floating: floating, displays: displays,
      spaceBar: bar)
  }

  /// Runs the drop's actions the way the observer does: the dragged window focused first.
  func apply(_ outcome: DragOutcome, dragging window: WindowID) -> (SpaceModel, [ActionStep]) {
    var model = model
    model.focus(window)
    guard case .run(let actions) = outcome else { return (model, []) }
    let context = ActionContext(
      frames: frames, displays: Dictionary(uniqueKeysWithValues: displays.map { ($0.0, $0.1) }))
    let steps = actions.map { WindowActions.plan($0, model: &model, context: context) }
    return (model, steps)
  }

  @Test func dropOnANeighbourRunsItsSwapKey() {
    let outcome = drop(primary, by: CGPoint(x: 600, y: 0), at: CGPoint(x: 700, y: 50))
    #expect(outcome == .run([catalog("swap-right")]))
    let (after, steps) = apply(outcome, dragging: primary)
    #expect(steps == [.arrange])
    #expect(after.space(one)?.windows == [top, primary, bottom, float])
  }

  @Test func dropOnATileNoSwapKeyReachesExchangesWithIt() {
    // From the primary, Swap Right reaches `top`; `bottom` is reachable by no heading.
    #expect(
      drop(primary, by: CGPoint(x: 600, y: 500), at: CGPoint(x: 700, y: 700)) == .exchange(bottom))
  }

  @Test func dropOnATileRunsTheSwapKeyThatReachesItPastANearerFloat() {
    // The float sits nearer the primary's right edge than `top`, but Swap Right skips floats.
    let near =
      Array(frames.dropLast())
      + [WindowFrame(float, CGRect(x: 520, y: 100, width: 200, height: 200))]
    let start = frames[0].frame
    let outcome = WindowDrag(
      window: primary, start: start, end: start.offsetBy(dx: 600, dy: 0),
      pointer: CGPoint(x: 900, y: 50)
    ).resolve(
      space: one, frames: near, floats: [float], floating: false, displays: displays,
      spaceBar: bar)
    #expect(outcome == .run([catalog("swap-right")]))
    var model = model
    model.focus(primary)
    let step = WindowActions.plan(
      .swap(.right), model: &model, context: ActionContext(frames: near))
    #expect(step == .arrange)
    #expect(model.space(one)?.windows == [top, primary, bottom, float])
    // Dropped on the float itself: nothing exchanges.
    let onFloat = WindowDrag(
      window: primary, start: start, end: start.offsetBy(dx: 600, dy: 0),
      pointer: CGPoint(x: 600, y: 200)
    ).resolve(
      space: one, frames: near, floats: [float], floating: false, displays: displays,
      spaceBar: bar)
    #expect(onFloat == .restore)
  }

  @Test func widthAndHeightChangesRunTheResizeKeysByTheDraggedAmount() {
    // The pointer holds the left and bottom edges that moved.
    let outcome = drop(
      top, by: CGPoint(x: -80, y: 0), grow: CGSize(width: 80, height: -30),
      at: CGPoint(x: 420, y: 370))
    #expect(
      outcome
        == .run([
          .resize(.columns, by: 80, edge: .leading), .resize(.rows, by: -30, edge: .trailing),
        ]))
    guard case .resize(let axis, _, _) = catalog("grow-width"), case .run(let actions) = outcome,
      case .resize(let dragged, _, _) = actions[0]
    else {
      Issue.record("not a resize")
      return
    }
    #expect(axis == dragged)
    let (_, steps) = apply(outcome, dragging: top)
    #expect(
      steps == [
        .resize(top, .columns, by: 80, edge: .leading),
        .resize(top, .rows, by: -30, edge: .trailing),
      ])
  }

  @Test func edgeResizeAtADisplayBoundaryStillOnlyAdjustsTheShare() {
    // Primary's right edge dragged to the display boundary: the pointer sits on, or just past,
    // the other display, yet only the share changes.
    for pointer in [CGPoint(x: 1000, y: 400), CGPoint(x: 1008, y: 400)] {
      let outcome = drop(primary, grow: CGSize(width: 500, height: 0), at: pointer)
      #expect(outcome == .run([.resize(.columns, by: 500, edge: .trailing)]))
      let (_, steps) = apply(outcome, dragging: primary)
      #expect(steps == [.resize(primary, .columns, by: 500, edge: .trailing)])
    }
  }

  @Test func moveWithIncidentalSizeChangeOnASpaceBarNameSendsOnceWithoutFollowing() {
    let outcome = drop(
      top, by: CGPoint(x: -400, y: 0), grow: CGSize(width: -70, height: 30),
      at: CGPoint(x: 80, y: 40))
    #expect(outcome == .run([catalog("send-to-space-\(two.rawValue)")]))
    let (after, steps) = apply(outcome, dragging: top)
    #expect(steps == [.send(top, from: one, at: 1, to: two, follow: false)])
    #expect(after.space(two)?.windows == [top])
  }

  @Test func moveWithIncidentalSizeChangeOnAnotherDisplayFollowsOnce() {
    let right = drop(
      top, by: CGPoint(x: 800, y: 30), grow: CGSize(width: -70, height: 30),
      at: CGPoint(x: 1500, y: 300))
    #expect(right == .run([catalog("follow-to-display-right")]))
    let (after, steps) = apply(right, dragging: top)
    #expect(steps == [.send(top, from: one, at: 1, to: two, follow: true)])
    #expect(after.space(two)?.windows == [top])
    // A resized float moved across displays still moves between Spaces.
    #expect(
      drop(
        float, by: CGPoint(x: 800, y: 0), grow: CGSize(width: -50, height: 0),
        at: CGPoint(x: 1500, y: 300), floating: true) == .run([catalog("follow-to-display-right")]))
  }

  @Test func moveWithIncidentalSizeChangeWithinTheDisplayPutsItBack() {
    let outcome = drop(
      top, by: CGPoint(x: -30, y: 20), grow: CGSize(width: -70, height: 0),
      at: CGPoint(x: 700, y: 50))
    #expect(outcome == .restore)
  }

  @Test func draggedResizeStopsAtTheOtherWindowsMinimum() {
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), windows: [primary, top, bottom],
      minimums: [top: CGSize(width: 450, height: 100)])
    var state = SpaceLayoutState()
    #expect(state.resize(primary, axis: .columns, by: 400, in: &input))
    #expect(state.arrange(input, focus: primary).tiles.first?.frame.width == 550)
    // Already at the constraint: a further drag changes nothing.
    #expect(!state.resize(primary, axis: .columns, by: 100, in: &input))
  }

  @Test func dropOnASpaceBarNameRunsItsSendKey() {
    let outcome = drop(top, by: CGPoint(x: -400, y: 0), at: CGPoint(x: 80, y: 40))
    #expect(outcome == .run([catalog("send-to-space-\(two.rawValue)")]))
    let (after, steps) = apply(outcome, dragging: top)
    #expect(steps == [.send(top, from: one, at: 1, to: two, follow: false)])
    #expect(after.space(two)?.windows == [top])
  }

  @Test func dropOnItsOwnSpaceBarNamePutsItBack() {
    #expect(target(top, by: CGPoint(x: -400, y: 0), at: CGPoint(x: 20, y: 40)) == nil)
    #expect(drop(top, by: CGPoint(x: -400, y: 0), at: CGPoint(x: 20, y: 40)) == .restore)
  }

  @Test func dropOnAnotherDisplayMovesIntoItsVisibleSpace() {
    let right = drop(top, by: CGPoint(x: 800, y: 0), at: CGPoint(x: 1500, y: 300))
    #expect(right == .run([catalog("follow-to-display-right")]))
    let (after, steps) = apply(right, dragging: top)
    #expect(steps == [.send(top, from: one, at: 1, to: two, follow: true)])
    #expect(after.space(two)?.windows == [top])
    // A display no heading reaches: Send and Follow to the Space it shows.
    let diagonal = drop(top, by: CGPoint(x: 2000, y: 900), at: CGPoint(x: 2500, y: 1200))
    #expect(diagonal == .run([catalog("follow-to-space-\(three.rawValue)")]))
  }

  @Test func cancelledOrUnchangedDragsDoNothing() {
    // Back where it started (a cancelled drag, or Ballast's own write).
    #expect(drop(top, at: CGPoint(x: 700, y: 50)) == .none)
    #expect(drop(top, by: CGPoint(x: 1, y: -1), at: CGPoint(x: 700, y: 50)) == .none)
    // Dropped over itself or empty space: put back.
    #expect(drop(top, by: CGPoint(x: 50, y: 20), at: CGPoint(x: 700, y: 50)) == .restore)
    #expect(drop(top, by: CGPoint(x: 50, y: 20), at: CGPoint(x: 5000, y: 5000)) == .restore)
  }

  @Test func floatsStayFree() {
    // Moved over a tile, or resized: kept where the user left it.
    #expect(
      drop(float, by: CGPoint(x: 500, y: -500), at: CGPoint(x: 700, y: 150), floating: true)
        == .keep)
    #expect(
      drop(float, grow: CGSize(width: 100, height: 0), at: CGPoint(x: 400, y: 675), floating: true)
        == .keep)
    // A tile dropped on a float, even one over another tile, swaps with nothing.
    #expect(drop(top, by: CGPoint(x: -400, y: 600), at: CGPoint(x: 200, y: 675)) == .restore)
    // Floats still move between Spaces.
    #expect(
      drop(float, by: CGPoint(x: 800, y: 0), at: CGPoint(x: 1500, y: 300), floating: true)
        == .run([catalog("follow-to-display-right")]))
  }

  func target(
    _ window: WindowID, by offset: CGPoint = .zero, grow: CGSize = .zero, at pointer: CGPoint,
    floating: Bool = false
  ) -> DropTarget? {
    let start = frames.first { $0.window == window }!.frame
    let end = CGRect(
      x: start.minX + offset.x, y: start.minY + offset.y, width: start.width + grow.width,
      height: start.height + grow.height)
    return WindowDrag(window: window, start: start, end: end, pointer: pointer).dropTarget(
      space: one, frames: frames, floats: [float], floating: floating, displays: displays,
      spaceBar: bar)
  }

  @Test func targetsMatchTheDropsTheyPreview() {
    let swap = CGPoint(x: 600, y: 0)
    #expect(target(primary, by: swap, at: CGPoint(x: 700, y: 50)) == .tile(top))
    #expect(
      target(primary, by: CGPoint(x: 600, y: 500), at: CGPoint(x: 700, y: 700)) == .tile(bottom))
    #expect(
      target(top, by: CGPoint(x: -400, y: 0), at: CGPoint(x: 70, y: 40))
        == .spaceBar(two, bar[1].1))
    #expect(
      target(top, by: CGPoint(x: 600, y: 0), at: CGPoint(x: 1500, y: 100)) == .display(two))
    // Incidental resize on a Space Bar name still previews the destination.
    #expect(
      target(
        top, by: CGPoint(x: -400, y: 0), grow: CGSize(width: 0, height: 30),
        at: CGPoint(x: 70, y: 40)) == .spaceBar(two, bar[1].1))
  }

  @Test func noTargetWhenTheDropResizesPutsBackOrDoesNothing() {
    #expect(
      target(top, grow: CGSize(width: 50, height: 0), at: CGPoint(x: 1050, y: 200)) == nil)
    #expect(target(top, by: CGPoint(x: 5, y: 5), at: CGPoint(x: 700, y: 100)) == nil)
    #expect(target(top, at: CGPoint(x: 700, y: 100)) == nil)
    // Over a float, or dragging a float over a tile: no swap.
    #expect(target(primary, by: CGPoint(x: 50, y: 0), at: CGPoint(x: 150, y: 650)) == nil)
    let move = CGPoint(x: 600, y: -500)
    #expect(target(float, by: move, at: CGPoint(x: 700, y: 50), floating: true) == nil)
  }
}

/// One Space in Track or BSP on a 1440×900 display without gaps. `drag` moves one edge of a
/// window the way the observer does: `WindowDrag.resolve`, `WindowActions.plan`, then
/// `SpaceLayoutState.resize`.
private struct EdgeDrag {
  var model = SpaceModel(names: ["One"])
  var input: LayoutInput
  var state: SpaceLayoutState
  let w: [WindowID]

  init(
    _ count: Int, _ layout: LayoutName, orientation: GridLayout.Axis = .columns,
    groupSize: Int = 1, ratios: [CGFloat?] = [], minimums: [Int: CGSize] = [:]
  ) {
    let w = (0..<count).map { WindowID(pid: 500, number: $0) }
    for window in w { model.adopt(window) }
    var preferences = LayoutPreferences()
    preferences.trackGroupSize = groupSize
    input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), windows: w,
      minimums: Dictionary(uniqueKeysWithValues: minimums.map { (w[$0.key], $0.value) }),
      preferences: preferences)
    state = SpaceLayoutState(layout: layout)
    state.setTrackSizing(TrackLayout.Sizing(orientation: orientation))
    state.setBSPSizing(BSPLayout.Sizing(ratios: ratios))
    self.w = w
  }

  var frames: [CGRect] { state.arrange(input, focus: nil).tiles.map(\.frame) }

  /// Moves `edge` of window `i` by `offset` points along `axis` (positive is right or down),
  /// the pointer on the moved edge, and returns what the drop resolved to.
  @discardableResult
  mutating func drag(_ i: Int, _ edge: ResizeEdge, _ axis: GridLayout.Axis, by offset: CGFloat)
    -> DragOutcome
  {
    let placed = state.arrange(input, focus: nil).tiles
    let start = placed.first { $0.window == w[i] }!.frame
    var end = start
    let columns = axis == .columns
    switch (edge, columns) {
    case (.leading, true):
      (end.origin.x, end.size.width) = (start.minX + offset, start.width - offset)
    case (.trailing, true): end.size.width += offset
    case (.leading, false):
      (end.origin.y, end.size.height) = (start.minY + offset, start.height - offset)
    case (.trailing, false): end.size.height += offset
    }
    let pointer =
      columns
      ? CGPoint(x: edge == .leading ? end.minX : end.maxX, y: end.midY)
      : CGPoint(x: end.midX, y: edge == .leading ? end.minY : end.maxY)
    let space = model.focusedSpace
    let outcome = WindowDrag(window: w[i], start: start, end: end, pointer: pointer).resolve(
      space: space, frames: placed, floats: [], floating: false,
      displays: [(space, input.bounds)], spaceBar: [])
    model.focus(w[i])
    guard case .run(let actions) = outcome else { return outcome }
    for action in actions {
      if case .resize(let id, let axis, let delta, let edge) = WindowActions.plan(
        action, model: &model, context: ActionContext(frames: placed))
      {
        state.resize(id, axis: axis, by: delta, edge: edge, in: &input)
      }
    }
    return outcome
  }
}

@Suite struct EdgeDragTests {
  @Test func trackMovesTheBoundaryUnderTheDraggedEdge() {
    // Three equal tracks, or three slots in one track, in both orientations. The middle
    // window's edge moves 100pt either way; only the boundary under it moves.
    let shapes: [(GridLayout.Axis, Int, GridLayout.Axis, CGFloat)] = [
      (.columns, 1, .columns, 480), (.rows, 3, .columns, 480),
      (.rows, 1, .rows, 300), (.columns, 3, .rows, 300),
    ]
    for (orientation, groupSize, axis, l) in shapes {
      let cases: [(ResizeEdge, CGFloat, [CGFloat])] = [
        (.leading, -100, [l - 100, l + 100, l]), (.leading, 100, [l + 100, l - 100, l]),
        (.trailing, 100, [l, l + 100, l - 100]), (.trailing, -100, [l, l - 100, l + 100]),
      ]
      for (edge, offset, lengths) in cases {
        var d = EdgeDrag(3, .track, orientation: orientation, groupSize: groupSize)
        let length = { (r: CGRect) in axis == .columns ? r.width : r.height }
        #expect(d.frames.map(length) == [l, l, l])
        let grow = edge == .leading ? -offset : offset
        #expect(d.drag(1, edge, axis, by: offset) == .run([.resize(axis, by: grow, edge: edge)]))
        #expect(d.frames.map(length) == lengths, "\(orientation) \(groupSize) \(edge) \(offset)")
      }
    }
  }

  @Test func trackOuterEdgesAndClamps() {
    var d = EdgeDrag(3, .track, minimums: [0: CGSize(width: 400, height: 100)])
    let start = d.frames
    d.drag(0, .leading, .columns, by: -50)
    d.drag(2, .trailing, .columns, by: 50)
    #expect(d.frames == start, "an outer edge moves no divider")
    // The left neighbour stops at its minimum; the right track never moves.
    d.drag(1, .leading, .columns, by: -1000)
    #expect(d.frames.map(\.width) == [400, 560, 480])
    d.drag(1, .leading, .columns, by: 540)
    #expect(d.frames.map(\.width) == [920, 40, 480])
  }

  @Test func bspMovesTheDividerUnderTheDraggedEdgeAndHoldsTheOther() {
    // Off-centre 0 | (1 / (2 | 3)): window 2 sits between dividers 0 (x 576) and 2 (x 1008).
    let start = [
      CGRect(x: 0, y: 0, width: 576, height: 900),
      CGRect(x: 576, y: 0, width: 864, height: 450),
      CGRect(x: 576, y: 450, width: 432, height: 450),
      CGRect(x: 1008, y: 450, width: 432, height: 450),
    ]
    let cases: [(ResizeEdge, CGFloat, [CGFloat])] = [
      (.leading, -100, [476, 476, 1008]), (.leading, 100, [676, 676, 1008]),
      (.trailing, 100, [576, 576, 1108]), (.trailing, -100, [576, 576, 908]),
      // Clamped at window 2's and window 0's minimums.
      (.leading, 400, [968, 968, 1008]), (.leading, -1000, [40, 40, 1008]),
    ]
    for (edge, offset, dividers) in cases {
      var d = EdgeDrag(4, .bsp, ratios: [0.4])
      #expect(d.frames == start)
      d.drag(2, edge, .columns, by: offset)
      let f = d.frames
      #expect([f[0].maxX, f[2].minX, f[2].maxX] == dividers, "\(edge) \(offset)")
      #expect(f[1].minX == f[0].maxX && f[3].minX == f[2].maxX && f[3].maxX == 1440)
      #expect(f[1].height == 450 && f[2].minY == 450)
    }
    // Rows: window 3's top edge is divider 1, two splits up.
    var d = EdgeDrag(4, .bsp, ratios: [0.4])
    d.drag(3, .leading, .rows, by: -100)
    #expect(d.frames.map(\.height) == [900, 350, 550, 550])
    // Window 0's left edge is the work area's.
    var outer = EdgeDrag(4, .bsp, ratios: [0.4])
    outer.drag(0, .leading, .columns, by: -50)
    #expect(outer.frames == start)
  }
}
