import BallastCore
import CoreGraphics
import Testing

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
/// A bar at the top and one at the bottom of the display.
private let bars = EdgeInsets(top: 30, bottom: 40)

/// One Space of five windows, the fourth floated, focus on the third.
private func space() -> (SpaceModel, SpaceID, [WindowID]) {
  var model = SpaceModel(names: ["Main"])
  let id = model.focusedSpace
  let all = (0..<5).map { WindowID(pid: 700, number: $0) }
  for w in all { model.adopt(w) }
  model.setFloating(all[3], true)
  model.focus(all[2])
  return (model, id, all)
}

private func input(_ model: SpaceModel, _ id: SpaceID) -> LayoutInput {
  let space = model.space(id)!
  let frames = Dictionary(
    uniqueKeysWithValues: space.windows.enumerated().map { i, w in
      (w, CGRect(x: 100 + 60 * i, y: 100 + 40 * i, width: 600, height: 400))
    })
  return LayoutInput(
    bounds: laptop, reserved: bars, gap: 8, windows: space.windows, floating: space.floating,
    frames: frames)
}

@Suite struct SevenLayoutsTests {
  @Test func everyLayoutPlacesTheSameSpaceClearOfBothBars() {
    let (model, id, w) = space()
    let before = model
    var arrangements: [LayoutName: Arrangement] = [:]
    for layout in LayoutName.all {
      var state = SpaceLayoutState()
      state.select(layout)
      #expect(state.layout == layout)
      let result = state.arrange(input(model, id), focus: model.focusTarget)
      // Scrolling's neighbours may hang off the display's sides, never under a bar.
      expectUsable(result, input(model, id), strips: layout == .scrolling)
      #expect(result.workArea.minY >= 30 && result.workArea.maxY <= 860, "\(layout) under a bar")
      for frame in (result.tiles + result.floats).map(\.frame) {
        #expect(
          frame.minY >= result.workArea.minY && frame.maxY <= result.workArea.maxY,
          "\(layout) placed \(frame) under a bar")
      }
      #expect(result.floats.map(\.window).contains(w[3]), "\(layout) tiled a floating window")
      #expect(result.frame(revealing: w[2]) != nil, "\(layout) cannot reach the focused window")
      arrangements[layout] = result
    }
    let tiles = LayoutName.all.map { arrangements[$0]!.tiles }
    for (i, a) in tiles.enumerated() {
      for b in tiles[(i + 1)...] { #expect(a != b, "two layouts place the windows alike") }
    }
    #expect(model == before, "choosing a layout must not change membership, order or focus")
    #expect(arrangements[.monocle]?.tiles.map(\.window) == [w[2]])
    #expect(arrangements[.floating]?.tiles.isEmpty == true)
  }

  @Test func goingThroughAllSevenKeepsEachLayoutsSizing() {
    let (model, id, w) = space()
    let shape = input(model, id)
    var state = SpaceLayoutState(layout: .stack, primaryRatio: 0.35)
    var live = shape
    state.select(.bsp)
    state.resize(w[1], axis: .columns, by: 120, in: &live)
    state.select(.scrolling)
    state.resize(w[2], axis: .columns, by: -90, in: &live)
    state.select(.stack)
    var shown: [LayoutName: Arrangement] = [:]
    for layout in LayoutName.all {
      state.select(layout)
      shown[layout] = state.arrange(shape, focus: model.focusTarget)
    }
    for layout in LayoutName.all.reversed() {
      state.select(layout)
      #expect(state.arrange(shape, focus: model.focusTarget) == shown[layout], "\(layout)")
    }
    #expect(state.layout == .stack)
    #expect(state.primaryRatio == 0.35)
  }

  @Test func monocleChosenDirectlyTogglesBackToWhereItCameFrom() {
    let (model, id, w) = space()
    var state = SpaceLayoutState()
    var working = WorkingLayouts()
    let resolved = ResolvedSpace(role: .builtIn, layout: .stack, isFallback: false)
    func show() { state.select(working.layout(of: id, resolved: resolved)) }
    working.set(.grid, for: id, resolved: resolved)
    show()
    state.toggleMaximize(w[1])
    working.set(.monocle, for: id, resolved: resolved)
    show()
    #expect(state.maximized == nil, "a layout change ends maximize")
    #expect(state.arrange(input(model, id), focus: model.focusTarget).raised == w[2])
    working.toggleMonocle(id, resolved: resolved)
    show()
    #expect(state.layout == .grid)

    working.set(.monocle, for: id, resolved: resolved)
    working.set(.track, for: id, resolved: resolved)
    working.toggleMonocle(id, resolved: resolved)
    show()
    #expect(state.layout == .monocle, "leaving Monocle directly forgets where it came from")
    working.toggleMonocle(id, resolved: resolved)
    show()
    #expect(state.layout == .track)
  }
}
