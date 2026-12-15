import BallastCore
import CoreGraphics
import Testing

private func windows(_ count: Int) -> [WindowID] {
  (0..<count).map { WindowID(pid: 300, number: $0) }
}

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let external = CGRect(x: 1440, y: 0, width: 2560, height: 1440)

/// Shown windows of `result`, checked against the shared rules and the Scrolling ones:
/// tiles are whole columns, left to right in Space order, a contiguous run of the strip,
/// full work-area height, and the focused window is one of them.
private func shown(
  _ result: Arrangement, _ input: LayoutInput, focus: WindowID?,
  sourceLocation: SourceLocation = #_sourceLocation
) -> [WindowID] {
  expectUsable(result, input, sourceLocation: sourceLocation)
  let ids = result.tiles.map(\.window)
  let tiled = input.tiled
  if let first = ids.first, let s = tiled.firstIndex(of: first) {
    #expect(
      Array(tiled[s..<(s + ids.count)]) == ids, "columns not a run", sourceLocation: sourceLocation)
  }
  #expect(
    result.tiles.map(\.frame.minX) == result.tiles.map(\.frame.minX).sorted(),
    sourceLocation: sourceLocation)
  for tile in result.tiles {
    #expect(tile.frame.height == result.workArea.height, sourceLocation: sourceLocation)
  }
  if let focus, tiled.contains(focus) {
    #expect(ids.contains(focus), "focus \(focus.number) not shown", sourceLocation: sourceLocation)
  }
  return ids
}

/// A window server stand-in: any frame is accepted as written.
private final class Server: ConcealClient {
  var frames: [WindowID: CGRect]
  init(_ frames: [WindowID: CGRect]) { self.frames = frames }
  func frame(of window: WindowID) -> Result<CGRect, FrameError> { .success(frames[window]!) }
  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    frames[window] = target
    return .success(())
  }
  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> { .success(false) }
  func unminimize(_ window: WindowID) -> Result<Void, FrameError> {
    .success(())
  }
}

private func screen(_ id: UInt32, _ r: CGRect) -> ScreenArea {
  ScreenArea(
    id: id, frame: CGRect(x: r.minX, y: -r.maxY, width: r.width, height: r.height),
    visible: CGRect(x: r.minX, y: -r.maxY, width: r.width, height: r.height), primaryHeight: 0)
}

@Suite struct ScrollingLayoutTests {
  @Test func proxiesTravelBothWaysWithoutSquashingAtTheDisplaySeam() throws {
    let ids = windows(4)
    let display = screen(2, external)
    let first = WindowFrame(ids[0], external)
    let last = WindowFrame(ids[3], external)
    for (a, b, sign) in [(first, last, -1.0), (last, first, 1.0)] {
      let slide = try #require(
        WindowSlide(from: a.window, to: b.window, order: ids, screen: display))
      let proxies = slide.proxies(from: [a], to: [b])
      let leaving = try #require(proxies.first { $0.start.window == a.window })
      let arriving = try #require(proxies.first { $0.start.window == b.window })
      #expect(leaving.start.frame == external)
      #expect(leaving.end == external.offsetBy(dx: sign * external.width, dy: 0).origin)
      #expect(arriving.start.frame == external.offsetBy(dx: -sign * external.width, dy: 0))
      #expect(arriving.end == external.origin)
    }
    #expect(WindowSlide(from: ids[0], to: ids[0], order: ids, screen: display) == nil)
  }

  @Test func sharedColumnsMoveOnceAndKeepTheirSpacing() throws {
    let ids = windows(3)
    let display = screen(1, laptop)
    let left = CGRect(x: 4, y: 8, width: 712, height: 884)
    let right = left.offsetBy(dx: 720, dy: 0)
    let slide = try #require(WindowSlide(from: ids[0], to: ids[1], order: ids, screen: display))
    let strip = slide.proxies(
      from: [WindowFrame(ids[0], left), WindowFrame(ids[1], right)],
      to: [WindowFrame(ids[1], left), WindowFrame(ids[2], right)])
    #expect(strip.map(\.start.window) == ids)
    for proxy in strip {
      #expect(proxy.end.x == proxy.start.frame.minX - 720)
      #expect(proxy.start.frame.size == left.size)
    }
  }

  /// Mixed widths (shares 0.3 to 0.9) and one window whose minimum exceeds its share.
  private func mixed() -> (LayoutInput, ScrollingLayout.Sizing) {
    let ids = windows(7)
    let input = LayoutInput(
      bounds: laptop, gap: 8, windows: ids,
      minimums: [ids[3]: CGSize(width: 1100, height: 2000)])
    var sizing = ScrollingLayout.Sizing()
    for (i, delta) in [-300, 0, 200, 0, 500, -400, 0].enumerated() {
      sizing = ScrollingLayout.resize(sizing, input, window: ids[i], by: CGFloat(delta))
    }
    return (input, sizing)
  }

  @Test func navigateEndToEndAndBackKeepsFocusShown() {
    let (input, start) = mixed()
    let ids = input.windows
    var state = SpaceLayoutState(layout: .scrolling)
    state.setScrollSizing(start)
    var forward: [[WindowID]] = []
    for focus in ids {
      let result = state.arrange(input, focus: focus)
      forward.append(shown(result, input, focus: focus))
      state.follow(input, focus: focus)
      // The minimum-size window gets its minimum width, not its share.
      if let tile = result.tiles.first(where: { $0.window == ids[3] }) {
        #expect(tile.frame.width == 1100)
      }
    }
    #expect(forward.first!.first == ids[0])
    #expect(forward.last!.last == ids.last)
    var backward: [[WindowID]] = []
    for focus in ids.reversed() {
      backward.append(shown(state.arrange(input, focus: focus), input, focus: focus))
      state.follow(input, focus: focus)
    }
    #expect(backward.last!.first == ids[0])
    // Moving within the viewport never scrolls it.
    for (a, b) in zip(forward, forward.dropFirst()) where b.contains(a.last!) {
      #expect(a.first == b.first || b.count > a.count)
    }
    // Same focus, same input: same arrangement.
    #expect(state.arrange(input, focus: ids[0]) == state.arrange(input, focus: ids[0]))
  }

  @Test func viewportMovesOnlyAsFarAsFocusNeeds() {
    let ids = windows(6)
    let input = LayoutInput(bounds: laptop, windows: ids)
    var sizing = ScrollingLayout.Sizing()
    // Two half-width columns fit: focusing 2 scrolls by one, then 1 stays shown.
    #expect(
      ScrollingLayout.arrange(input, sizing: sizing, focus: ids[0]).tiles.map(\.window) == [
        ids[0], ids[1],
      ])
    sizing = sizing.scrolled(input, focus: ids[2])
    #expect(
      ScrollingLayout.arrange(input, sizing: sizing, focus: ids[2]).tiles.map(\.window) == [
        ids[1], ids[2],
      ])
    sizing = sizing.scrolled(input, focus: ids[1])
    #expect(
      ScrollingLayout.arrange(input, sizing: sizing, focus: ids[1]).tiles.map(\.window) == [
        ids[1], ids[2],
      ])
    sizing = sizing.scrolled(input, focus: ids[5])
    let end = ScrollingLayout.arrange(input, sizing: sizing, focus: ids[5])
    #expect(end.tiles.map(\.window) == [ids[4], ids[5]])
    #expect(end.overflow == Array(ids[..<4]))
    #expect(
      end.tiles.map(\.frame) == [
        CGRect(x: 0, y: 0, width: 720, height: 900), CGRect(x: 720, y: 0, width: 720, height: 900),
      ])
  }

  /// Walks focus through every column and back, checking each step shows the pair starting
  /// at the next of `firsts`, on whole points from the area's left edge, with the rest
  /// overflowing. `widths` adding up to the area with the gap means the pair fills it exactly.
  private func walk(
    _ input: LayoutInput, sizing start: ScrollingLayout.Sizing, widths: [CGFloat],
    firsts: [Int] = [0, 0, 1, 2, 3, 4, 4, 4, 3, 2, 1, 0],
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let ids = input.tiled
    var sizing = start
    for (focus, first) in zip(Array(ids.indices) + ids.indices.reversed(), firsts) {
      sizing = sizing.scrolled(input, focus: ids[focus])
      let result = ScrollingLayout.arrange(input, sizing: sizing, focus: ids[focus])
      let area = result.workArea
      #expect(
        shown(result, input, focus: ids[focus], sourceLocation: sourceLocation)
          == [ids[first], ids[first + 1]], sourceLocation: sourceLocation)
      #expect(
        result.overflow == ids.filter { id in !result.tiles.contains { $0.window == id } },
        sourceLocation: sourceLocation)
      let frames = result.tiles.map(\.frame)
      #expect(
        frames.map(\.width) == [widths[first], widths[first + 1]], sourceLocation: sourceLocation)
      #expect(frames[0].minX == area.minX, sourceLocation: sourceLocation)
      #expect(frames[1].minX == frames[0].maxX + input.gap, sourceLocation: sourceLocation)
      #expect(frames[1].maxX <= area.maxX, sourceLocation: sourceLocation)
      for frame in frames {
        #expect(frame.minX == frame.minX.rounded(), sourceLocation: sourceLocation)
      }
    }
  }

  @Test func twoHalfColumnsFillOddWorkAreasAndGaps() {
    let ids = windows(6)
    // 1001 + 8 splits into 504.5-point slots: one column takes the odd point.
    let odd = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1001, height: 600), gap: 8, outerGap: 0, windows: ids)
    walk(odd, sizing: ScrollingLayout.Sizing(), widths: [497, 496, 497, 496, 497, 496])
    // An even area with an odd gap.
    let even = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 600), gap: 7, outerGap: 0, windows: ids)
    walk(even, sizing: ScrollingLayout.Sizing(), widths: [497, 496, 497, 496, 497, 496])
    // Outer gaps on a display left of the primary leave the same 1001-point area.
    let left = LayoutInput(
      bounds: CGRect(x: -1011, y: 0, width: 1011, height: 600), gap: 8, outerGap: 5, windows: ids)
    #expect(ScrollingLayout.arrange(left, focus: ids[0]).workArea.minX == -1006)
    walk(left, sizing: ScrollingLayout.Sizing(), widths: [497, 496, 497, 496, 497, 496])
    // Resizing keeps whole-point widths: the resized pair fills the area, the pair after it
    // leaves room, and the pair that no longer fits is never shown in either direction.
    var sizing = ScrollingLayout.resize(ScrollingLayout.Sizing(), odd, window: ids[2], by: 100)
    sizing = ScrollingLayout.resize(sizing, odd, window: ids[3], by: -101)
    walk(
      odd, sizing: sizing, widths: [497, 496, 597, 396, 497, 496],
      firsts: [0, 0, 2, 2, 3, 4, 4, 4, 3, 2, 0, 0])
  }

  @Test func focusInsideAFittingRunKeepsItsFramesAndMinimumsStillForceOneColumn() {
    let ids = windows(4)
    let input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1001, height: 600), gap: 8, outerGap: 0, windows: ids)
    var sizing = ScrollingLayout.Sizing().scrolled(input, focus: ids[0])
    let before = ScrollingLayout.arrange(input, sizing: sizing, focus: ids[0])
    sizing = sizing.scrolled(input, focus: ids[1])
    #expect(ScrollingLayout.arrange(input, sizing: sizing, focus: ids[1]) == before)
    // A real minimum wider than half the area leaves room for one column only.
    let wide = LayoutInput(
      bounds: input.bounds, gap: 8, outerGap: 0, windows: ids,
      minimums: [ids[1]: CGSize(width: 600, height: 0)])
    sizing = ScrollingLayout.Sizing().scrolled(wide, focus: ids[1])
    let result = ScrollingLayout.arrange(wide, sizing: sizing, focus: ids[1])
    #expect(shown(result, wide, focus: ids[1]) == [ids[1]])
    #expect(result.tiles[0].frame.width == 600)
  }

  @Test func focusFirstScrollsFocusedColumnToLeftEdgeAndBackfillsEnd() {
    let ids = windows(6)
    var input = LayoutInput(bounds: laptop, windows: ids)
    input.preferences.scrollingFocusFirst = true
    var sizing = ScrollingLayout.Sizing()
    sizing = sizing.scrolled(input, focus: ids[1])
    #expect(
      ScrollingLayout.arrange(input, sizing: sizing, focus: ids[1]).tiles.map(\.window) == [
        ids[1], ids[2],
      ])
    // Focus moving within the visible run still scrolls it to the first position.
    sizing = sizing.scrolled(input, focus: ids[2])
    #expect(
      ScrollingLayout.arrange(input, sizing: sizing, focus: ids[2]).tiles.map(\.window) == [
        ids[2], ids[3],
      ])
    // The last column cannot be first without leaving a gap, so the strip backfills.
    sizing = sizing.scrolled(input, focus: ids[5])
    #expect(
      ScrollingLayout.arrange(input, sizing: sizing, focus: ids[5]).tiles.map(\.window) == [
        ids[4], ids[5],
      ])
    // Without a tiled focus the viewport stays put.
    #expect(sizing.scrolled(input, focus: nil) == sizing)
  }

  @Test func centerSplitsUnusedWidthKeepingExplicitWidths() {
    let ids = windows(2)
    var input = LayoutInput(bounds: laptop, windows: ids)
    input.preferences.scrollingWidth = 60
    input.preferences.scrollingCenter = true
    let sizing = ScrollingLayout.resize(ScrollingLayout.Sizing(), input, window: ids[1], by: -300)
    let tiles = ScrollingLayout.arrange(input, sizing: sizing, focus: ids[0]).tiles
    // 864 + 564 = 1428 of 1440: the 12 spare points split evenly around the run.
    #expect(tiles.map(\.window) == ids)
    #expect(tiles.map(\.frame.width) == [864, 564])
    #expect(tiles.map(\.frame.minX) == [6, 870])
    input.preferences.scrollingCenter = false
    #expect(ScrollingLayout.arrange(input, sizing: sizing, focus: ids[0]).tiles[0].frame.minX == 0)
  }

  @Test func resizeStopsAtMinimumAndWorkArea() {
    let ids = windows(3)
    let input = LayoutInput(
      bounds: laptop, windows: ids, minimums: [ids[0]: CGSize(width: 600, height: 100)])
    var sizing = ScrollingLayout.resize(ScrollingLayout.Sizing(), input, window: ids[0], by: -5000)
    #expect(ScrollingLayout.arrange(input, sizing: sizing).tiles[0].frame.width == 600)
    sizing = ScrollingLayout.resize(sizing, input, window: ids[0], by: 5000)
    let wide = ScrollingLayout.arrange(input, sizing: sizing, focus: ids[0])
    #expect(wide.tiles == [WindowFrame(ids[0], CGRect(x: 0, y: 0, width: 1440, height: 900))])
    expectUsable(wide, input)
    // A tiny display: columns shrink with the work area and focus stays shown.
    let tiny = LayoutInput(bounds: CGRect(x: 0, y: 0, width: 90, height: 60), windows: ids)
    for focus in ids {
      _ = shown(ScrollingLayout.arrange(tiny, sizing: sizing, focus: focus), tiny, focus: focus)
    }
  }

  @Test func closingKeepsOrderAndFocusShown() {
    let ids = windows(6)
    var model = SpaceModel(names: ["One"])
    for id in ids { model.adopt(id) }
    var state = SpaceLayoutState(layout: .scrolling)
    let input = { LayoutInput(bounds: laptop, windows: model.space(model.focusedSpace)!.windows) }
    for focus in ids[...3] {
      model.focus(focus)
      state.follow(input(), focus: focus)
    }
    #expect(state.arrange(input(), focus: ids[3]).tiles.map(\.window) == [ids[2], ids[3]])
    // Close the viewport's first column, then the focused one.
    model.remove(ids[2])
    var focus = model.focusTarget
    var result = state.arrange(input(), focus: focus)
    #expect(shown(result, input(), focus: focus) == [ids[3], ids[4]])
    state.follow(input(), focus: focus)
    model.remove(ids[3])
    focus = model.focusTarget
    #expect(focus == ids[1])
    result = state.arrange(input(), focus: focus)
    #expect(shown(result, input(), focus: focus).contains(ids[1]))
    #expect(model.space(model.focusedSpace)!.windows == [ids[0], ids[1], ids[4], ids[5]])
    // Close everything but one: it fills its column from the left.
    for id in [ids[0], ids[1], ids[4]] { model.remove(id) }
    result = state.arrange(input(), focus: model.focusTarget)
    #expect(result.tiles == [WindowFrame(ids[5], CGRect(x: 0, y: 0, width: 720, height: 900))])
  }

  @Test func returningFromAnotherSpaceKeepsViewportAndOrder() {
    let ids = windows(5)
    var model = SpaceModel(names: ["One", "Two"])
    let one = model.spaceOrder[0]
    let two = model.spaceOrder[1]
    for id in ids { model.adopt(id, into: one) }
    var state = SpaceLayoutState(layout: .scrolling)
    let input = { LayoutInput(bounds: laptop, windows: model.space(one)!.windows) }
    state.setScrollSizing(
      ScrollingLayout.resize(state.scrollSizing, input(), window: ids[3], by: 200))
    for focus in ids[...3] {
      model.focus(focus)
      state.follow(input(), focus: focus)
    }
    let before = state.arrange(input(), focus: model.space(one)!.lastFocus)
    // Show Two and come back: this Space's state and order are untouched.
    model.focusSpace(two)
    model.focusSpace(one)
    #expect(state.arrange(input(), focus: model.space(one)!.lastFocus) == before)
    // Send window 1 away and bring it back: it returns at the end and focus reveals it.
    model.move(ids[1], to: two)
    state.follow(input(), focus: model.space(one)!.lastFocus)
    model.move(ids[1], to: one)
    #expect(model.space(one)!.windows == [ids[0], ids[2], ids[3], ids[4], ids[1]])
    let back = state.arrange(input(), focus: ids[1])
    #expect(shown(back, input(), focus: ids[1]).last == ids[1])
    // Window 3 kept its width through all of it.
    state.follow(input(), focus: ids[3])
    let wide = state.arrange(input(), focus: ids[3]).tiles.first { $0.window == ids[3] }
    #expect(wide?.frame.width == 920)
  }

  @Test func displayCollapseRecomputesViewport() {
    let ids = windows(8)
    var state = SpaceLayoutState(layout: .scrolling)
    // Columns at least 900 wide: two fit the external display, one the laptop.
    let minimums = Dictionary(uniqueKeysWithValues: ids.map { ($0, CGSize(width: 900, height: 0)) })
    let big = LayoutInput(bounds: external, gap: 10, windows: ids, minimums: minimums)
    let small = LayoutInput(bounds: laptop, gap: 10, windows: ids, minimums: minimums)
    state.follow(big, focus: ids[6])
    let wide = shown(state.arrange(big, focus: ids[6]), big, focus: ids[6])
    // Collapse onto the laptop: fewer columns, same order, focus still shown.
    state.follow(small, focus: ids[6])
    let narrow = shown(state.arrange(small, focus: ids[6]), small, focus: ids[6])
    #expect(narrow.count < wide.count)
    // And back: as many columns as before, starting where the laptop viewport did.
    state.follow(big, focus: ids[6])
    #expect(wide == [ids[5], ids[6]])
    #expect(shown(state.arrange(big, focus: ids[6]), big, focus: ids[6]) == [ids[6], ids[7]])
    // Floats are kept reachable and never become columns.
    let floated = LayoutInput(
      bounds: laptop, windows: ids, floating: [ids[2]],
      frames: [ids[2]: CGRect(x: 5000, y: 5000, width: 400, height: 300)])
    let result = state.arrange(floated, focus: ids[2])
    _ = shown(result, floated, focus: ids[2])
    #expect(!result.tiles.map(\.window).contains(ids[2]))
  }

  @Test func offViewportWindowsAreConcealedClearOfAdjacentDisplays() {
    let ids = windows(6)
    let screens = [screen(1, laptop), screen(2, external)]
    // Concealed windows of the laptop Space start where they were last shown.
    let server = Server(
      Dictionary(
        uniqueKeysWithValues: ids.map { ($0, CGRect(x: 100, y: 100, width: 700, height: 800)) }))
    var concealer = Concealer()
    var state = SpaceLayoutState(layout: .scrolling)
    let input = LayoutInput(bounds: screens[0].visible, gap: 8, windows: ids)
    for focus in ids + ids.reversed() {
      state.follow(input, focus: focus)
      let result = state.arrange(input, focus: focus)
      let report = concealer.switchSpaces(
        conceal: result.overflow, reveal: result.tiles.map(\.window), screens: screens,
        client: server)
      #expect(report.failure == nil)
      for tile in result.tiles {
        server.frames[tile.window] = tile.frame
        #expect(screens[0].visible.contains(tile.frame))
        #expect(!tile.frame.intersects(screens[1].frame), "column spills onto the neighbour")
      }
      for window in result.overflow {
        #expect(Concealer.exposure(server.frames[window]!, on: screens) <= Concealer.maxExposure)
      }
      #expect(Set(concealer.concealed.keys) == Set(result.overflow))
    }
  }
}
