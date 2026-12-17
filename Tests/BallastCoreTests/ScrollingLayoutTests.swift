import BallastCore
import CoreGraphics
import Testing

private func windows(_ count: Int) -> [WindowID] {
  (0..<count).map { WindowID(pid: 300, number: $0) }
}

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let external = CGRect(x: 1440, y: 0, width: 2560, height: 1440)

/// Shown windows of `result`, checked against the shared rules and the Scrolling ones:
/// tiles left to right in Space order, a contiguous run of the strip, full work-area height,
/// and the focused window is one of them, whole and inside the work area.
private func shown(
  _ result: Arrangement, _ input: LayoutInput, focus: WindowID?,
  sourceLocation: SourceLocation = #_sourceLocation
) -> [WindowID] {
  expectUsable(result, input, strips: true, sourceLocation: sourceLocation)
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
    #expect(result.raised == nil || result.raised == focus, sourceLocation: sourceLocation)
    #expect(ids.contains(focus), "focus \(focus.number) not shown", sourceLocation: sourceLocation)
    let frame = result.tiles.first { $0.window == focus }?.frame ?? .null
    #expect(result.workArea.contains(frame), "focus cut off", sourceLocation: sourceLocation)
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
      #expect(leaving.end == external.offsetBy(dx: sign * external.width, dy: 0))
      #expect(arriving.start.frame == external.offsetBy(dx: -sign * external.width, dy: 0))
      #expect(arriving.end == external)
    }
    #expect(WindowSlide(from: ids[0], to: ids[0], order: ids, screen: display) == nil)
  }

  @Test func repeatedWindowsUseOnlyTheirFirstFrames() throws {
    let ids = windows(2)
    let slide = try #require(
      WindowSlide(from: ids[0], to: ids[1], order: ids, screen: screen(1, laptop)))
    let shared = WindowFrame(ids[0], laptop)
    let shifted = laptop.offsetBy(dx: -100, dy: 0)
    let arrival = WindowFrame(ids[1], laptop)
    let proxies = slide.proxies(
      from: [shared, WindowFrame(ids[0], shifted)],
      to: [shared, WindowFrame(ids[0], shifted), arrival, arrival])
    #expect(proxies.map(\.start.window) == ids)
    #expect(proxies.map(\.start.frame) == [laptop, laptop.offsetBy(dx: laptop.width, dy: 0)])
    #expect(proxies.map(\.end) == [laptop, laptop])
  }

  @Test func reversingSlideContinuesBothVisibleProxies() throws {
    let ids = windows(2)
    let display = screen(1, laptop)
    let reverse = try #require(WindowSlide(from: ids[1], to: ids[0], order: ids, screen: display))
    let returning = laptop.offsetBy(dx: -300, dy: 0)
    let leaving = laptop.offsetBy(dx: laptop.width - 300, dy: 0)
    let proxies = reverse.proxies(
      from: [WindowFrame(ids[1], laptop)], to: [WindowFrame(ids[0], laptop)],
      continuing: [ids[0]: returning, ids[1]: leaving])
    #expect(proxies.map(\.start.frame) == [leaving, returning])
    #expect(proxies.map(\.end) == [laptop.offsetBy(dx: laptop.width, dy: 0), laptop])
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
      #expect(proxy.end.minX == proxy.start.frame.minX - 720)
      #expect(proxy.start.frame.size == left.size)
    }
  }

  /// Mixed widths (shares 0.3 to 0.9) and one window whose minimum exceeds its share.
  private func mixed() -> (LayoutInput, SpaceLayoutState) {
    let ids = windows(7)
    var input = LayoutInput(
      bounds: laptop, gap: 8, windows: ids,
      minimums: [ids[3]: CGSize(width: 1100, height: 2000)])
    var state = SpaceLayoutState(layout: .scrolling)
    for (i, delta) in [(0, -300), (2, 200), (4, 500), (5, -400)] {
      state.resize(ids[i], axis: .columns, by: CGFloat(delta), in: &input)
    }
    return (input, state)
  }

  @Test func navigateEndToEndAndBackKeepsFocusShownAndWidthsFixed() {
    let (input, start) = mixed()
    var state = start
    let ids = input.windows
    var widths: [WindowID: CGFloat] = [:]
    var forward: [[WindowID]] = []
    for focus in ids {
      let result = state.arrange(input, focus: focus)
      forward.append(shown(result, input, focus: focus))
      state.follow(input, focus: focus)
      // Neighbours are never resized to fit a strip: each window keeps one width throughout.
      for tile in result.tiles {
        #expect(widths[tile.window, default: tile.frame.width] == tile.frame.width)
        widths[tile.window] = tile.frame.width
      }
    }
    // The minimum-size window gets its minimum width, not its share.
    #expect(widths[ids[3]] == 1100)
    #expect(forward.first!.first == ids[0])
    #expect(forward.last!.last == ids.last)
    var backward: [[WindowID]] = []
    for focus in ids.reversed() {
      backward.append(shown(state.arrange(input, focus: focus), input, focus: focus))
      state.follow(input, focus: focus)
    }
    #expect(backward.last!.first == ids[0])
    #expect(backward.reversed() == forward)
    // Same focus, same input: same arrangement.
    #expect(state.arrange(input, focus: ids[0]) == state.arrange(input, focus: ids[0]))
  }

  @Test func stripsOfBothNeighboursFillFromTheInnerGapToTheDisplayEdge() {
    let ids = windows(3)
    let cases: [(bounds: CGRect, gap: CGFloat, outer: CGFloat, width: Int)] = [
      (laptop, 8, 8, 50), (laptop, 8, 0, 50), (laptop, 0, 0, 50), (laptop, 8, 8, 90),
      // Odd widths and gaps, and a display left of the primary.
      (CGRect(x: 0, y: 0, width: 1001, height: 600), 8, 0, 50),
      (CGRect(x: 0, y: 0, width: 1000, height: 600), 7, 5, 75),
      (CGRect(x: -1011, y: 0, width: 1011, height: 600), 8, 5, 50),
    ]
    for (bounds, gap, outer, width) in cases {
      var input = LayoutInput(bounds: bounds, gap: gap, outerGap: outer, windows: ids)
      input.preferences.scrollingWidth = width
      let result = ScrollingLayout.arrange(input, focus: ids[1])
      let area = result.workArea
      #expect(shown(result, input, focus: ids[1]) == ids)
      #expect(result.overflow.isEmpty)
      #expect(result.raised == nil)
      let frames = result.tiles.map(\.frame)
      // Neighbours hang off the open edges, one gap from the focused column.
      #expect(frames[0].minX < area.minX && frames[0].maxX > area.minX)
      #expect(frames[0].maxX + gap == frames[1].minX)
      #expect(frames[1].maxX + gap == frames[2].minX)
      #expect(frames[2].maxX > area.maxX && frames[2].minX < area.maxX)
      // The focused column sits whole in the middle: both strips within a point.
      let left = frames[1].minX - gap - area.minX
      let right = area.maxX - frames[2].minX
      #expect(left > 0 && abs(left - right) <= 1)
      // Every column keeps its own width.
      for frame in frames {
        #expect(abs(frame.width - frames[1].width) <= 1)
      }
    }
  }

  @Test func neighboursKeepTheirWidthAtTheirAppMinimum() {
    // The supervised case: columns 90% wide, every app refusing less than 500 points.
    let ids = windows(3)
    let minimums = Dictionary(uniqueKeysWithValues: ids.map { ($0, CGSize(width: 500, height: 0)) })
    var input = LayoutInput(bounds: laptop, gap: 8, outerGap: 0, windows: ids, minimums: minimums)
    input.preferences.scrollingWidth = 90
    let result = ScrollingLayout.arrange(input, focus: ids[1])
    #expect(shown(result, input, focus: ids[1]) == ids)
    #expect(result.tiles.map(\.frame.width) == [1295, 1295, 1296])
    #expect(result.tiles.map(\.frame.minX) == [-1231, 72, 1375])
  }

  @Test func stripsStackBehindTheFocusedColumnAtAnEdgeAnotherDisplayTouches() {
    let ids = windows(3)
    let screens = [screen(1, laptop), screen(2, external)]
    #expect(screens[0].neighbours(in: screens) == (false, true))
    #expect(screens[1].neighbours(in: screens) == (true, false))
    #expect(screens[0].neighbours(in: [screens[0]]) == (false, false))
    for display in screens {
      var input = LayoutInput(bounds: display.visible, gap: 8, windows: ids)
      (input.displayLeft, input.displayRight) = display.neighbours(in: screens)
      let result = ScrollingLayout.arrange(input, focus: ids[1])
      #expect(shown(result, input, focus: ids[1]) == ids)
      #expect(result.raised == ids[1])
      let area = result.workArea
      let frames = result.tiles.map(\.frame)
      for (tile, frame) in zip(result.tiles, frames) {
        for other in screens where other.id != display.id {
          #expect(!frame.intersects(other.frame), "\(tile.window.number) spills over")
        }
      }
      if input.displayLeft {
        #expect(frames[0].minX == area.minX)
        #expect(frames[2].maxX > area.maxX)
      } else {
        #expect(frames[0].minX < area.minX)
        #expect(frames[2].maxX == area.maxX)
      }
      // Widths stay as they are; the shared side only moves, never shrinks.
      #expect(Set(frames.map(\.width)).count == 1)
    }
  }

  @Test(arguments: [40, 33], [false, true])
  func distantColumnsOverflowAtSharedEdges(width: Int, left: Bool) {
    let ids = windows(5)
    let focus = left ? ids[4] : ids[0]
    var input = LayoutInput(bounds: laptop, gap: 8, windows: ids)
    input.preferences.scrollingWidth = width
    let open = ScrollingLayout.arrange(input, focus: focus)
    let count = width == 40 ? 2 : 3
    let crossing = left ? ids[4 - count] : ids[count]
    #expect(open.tiles.contains { $0.window == crossing && !open.workArea.contains($0.frame) })

    (input.displayLeft, input.displayRight) = (left, !left)
    let result = ScrollingLayout.arrange(input, focus: focus)
    let visible = left ? ids.suffix(count) : ids.prefix(count)
    #expect(shown(result, input, focus: focus) == Array(visible))
    #expect(result.tiles == open.tiles.filter { $0.window != crossing })
    #expect(result.overflow.contains(crossing))
    #expect(result.raised == nil)
  }

  @Test(arguments: [false, true])
  func widePinnedNeighbourCannotCoverTheOpenStrip(left: Bool) {
    let ids = windows(3)
    let wide = left ? ids[0] : ids[2]
    var input = LayoutInput(
      bounds: laptop, gap: 8, windows: ids, minimums: [wide: CGSize(width: 1300, height: 40)])
    let open = ScrollingLayout.arrange(input, focus: ids[1])
    (input.displayLeft, input.displayRight) = (left, !left)
    let result = ScrollingLayout.arrange(input, focus: ids[1])
    _ = shown(result, input, focus: ids[1])
    #expect(result.tiles == open.tiles.filter { $0.window != wide })
    #expect(result.overflow == [wide])
    #expect(result.raised == nil)
  }

  @Test func twoWideNeighboursShareOnlyTheFocusedTilesSpace() {
    let ids = windows(3)
    let minimum = CGSize(width: 1300, height: 40)
    var input = LayoutInput(
      bounds: laptop, gap: 8, windows: ids, minimums: [ids[0]: minimum, ids[2]: minimum])
    input.displayLeft = true
    input.displayRight = true
    let shared = ScrollingLayout.arrange(input, focus: ids[1])
    #expect(shown(shared, input, focus: ids[1]) == [ids[0], ids[1]])
    #expect(shared.raised == ids[1])
    #expect(shared.overflow == [ids[2]])
  }

  @Test func endsShowOnlyTheirRealNeighbour() {
    let ids = windows(4)
    let input = LayoutInput(bounds: laptop, gap: 8, outerGap: 0, windows: ids)
    let first = ScrollingLayout.arrange(input, focus: ids[0])
    #expect(shown(first, input, focus: ids[0]) == [ids[0], ids[1]])
    #expect(first.tiles.map(\.frame.minX) == [0, 724])
    #expect(first.tiles[1].frame.maxX == 1440)
    #expect(first.overflow == [ids[2], ids[3]])
    let last = ScrollingLayout.arrange(input, focus: ids[3])
    #expect(shown(last, input, focus: ids[3]) == [ids[2], ids[3]])
    #expect(last.tiles.map(\.frame.minX) == [0, 724])
    #expect(last.overflow == [ids[0], ids[1]])
    // Next to an end the other neighbour is further out and stays away.
    let second = ScrollingLayout.arrange(input, focus: ids[1])
    #expect(shown(second, input, focus: ids[1]) == [ids[0], ids[1], ids[2]])
    #expect(second.overflow == [ids[3]])
    for tile in first.tiles + last.tiles + second.tiles { #expect(tile.frame.width == 716) }
  }

  @Test func mixedWidthsKeepTheFocusedColumnWholeAndCentred() {
    let ids = windows(3)
    let input = LayoutInput(bounds: laptop, gap: 8, outerGap: 0, windows: ids)
    // Widths 424, 1280 and 716: the middle one leaves 72 points each side.
    var sizing = ScrollingLayout.resize(ScrollingLayout.Sizing(), input, window: ids[0], by: -292)
    sizing = ScrollingLayout.resize(sizing, input, window: ids[1], by: 564)
    let result = ScrollingLayout.arrange(input, sizing: sizing, focus: ids[1])
    #expect(shown(result, input, focus: ids[1]) == ids)
    #expect(result.tiles.map(\.frame.width) == [424, 1280, 716])
    #expect(result.tiles.map(\.frame.minX) == [-352, 80, 1368])
    // A neighbour narrower than its side never leaves blank space past the row's end.
    let short = ScrollingLayout.arrange(input, sizing: sizing, focus: ids[0])
    #expect(shown(short, input, focus: ids[0]) == [ids[0], ids[1]])
    #expect(short.tiles.map(\.frame.minX) == [0, 432])
    // A column as wide as the display shows alone.
    sizing = ScrollingLayout.resize(sizing, input, window: ids[1], by: 5000)
    let alone = ScrollingLayout.arrange(input, sizing: sizing, focus: ids[1])
    #expect(alone.tiles == [WindowFrame(ids[1], CGRect(x: 0, y: 0, width: 1440, height: 900))])
    #expect(alone.overflow == [ids[0], ids[2]])
  }

  @Test func everyColumnShowsInFullWhenTheyAllFit() {
    let ids = windows(3)
    var input = LayoutInput(bounds: laptop, gap: 8, outerGap: 0, windows: ids)
    input.preferences.scrollingWidth = 30
    let result = ScrollingLayout.arrange(input, focus: ids[1])
    expectUsable(result, input)
    #expect(result.tiles.map(\.window) == ids)
    #expect(result.overflow.isEmpty)
    let single = LayoutInput(bounds: laptop, gap: 8, outerGap: 0, windows: [ids[0]])
    let alone = ScrollingLayout.arrange(single, focus: ids[0])
    expectUsable(alone, single)
    #expect(alone.tiles.map(\.window) == [ids[0]])
  }

  @Test func focusFirstPutsTheFocusedColumnAtTheLeftEdgeBackfillingTheEnd() {
    let ids = windows(6)
    var input = LayoutInput(bounds: laptop, windows: ids)
    input.preferences.scrollingFocusFirst = true
    let middle = ScrollingLayout.arrange(input, focus: ids[2])
    #expect(middle.tiles.map(\.window) == [ids[2], ids[3]])
    #expect(middle.tiles[0].frame.minX == 0)
    #expect(middle.tiles[1].frame.maxX == 1440)
    // The last column cannot be first without leaving a gap, so its neighbour shows before it.
    let end = ScrollingLayout.arrange(input, focus: ids[5])
    #expect(end.tiles.map(\.window) == [ids[4], ids[5]])
    // Without a tiled focus the strip stays around the column last shown.
    var sizing = ScrollingLayout.Sizing().scrolled(input, focus: ids[2])
    #expect(sizing.scrolled(input, focus: nil) == sizing)
    sizing = sizing.scrolled(input, focus: WindowID(pid: 1, number: 99))
    #expect(sizing.anchor == ids[2])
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

  @Test func slidingMovesTheWholeRowWithoutResizingIt() throws {
    let ids = windows(4)
    let input = LayoutInput(bounds: laptop, gap: 8, outerGap: 0, windows: ids)
    let before = ScrollingLayout.arrange(input, focus: ids[0])
    let after = ScrollingLayout.arrange(input, focus: ids[1])
    let slide = try #require(
      WindowSlide(from: ids[0], to: ids[1], order: ids, screen: screen(1, laptop)))
    let proxies = slide.proxies(from: before.tiles, to: after.tiles)
    #expect(Set(proxies.map(\.start.window)) == Set(ids[...2]))
    for proxy in proxies {
      // Focusing right moves every window left by the same amount, at its own size.
      #expect(proxy.end.size == proxy.start.frame.size)
      #expect(proxy.end.minX - proxy.start.frame.minX == -362)
    }
    for tile in after.tiles {
      #expect(proxies.first { $0.start.window == tile.window }?.end == tile.frame)
    }
  }

  @Test(arguments: [LayoutName.scrolling, .monocle])
  func absentColumnKeepsItsWidthWhileTheViewportFollowsFocus(_ layout: LayoutName) {
    let ids = windows(3)
    var model = SpaceModel(names: ["One"])
    for id in ids { model.adopt(id) }
    let space = model.spaces[0]
    var input = LayoutInput(bounds: laptop, windows: ids)
    var state = SpaceLayoutState(layout: .scrolling)
    state.resize(ids[1], axis: .columns, by: 288, in: &input)
    let before = state.arrange(input, in: space, focus: ids[1])
    #expect(before.frame(revealing: ids[1])?.width == 1008)

    state.select(layout)
    input.windows.remove(at: 1)
    let away = state.arrange(input, in: space, focus: ids[2])
    #expect(away.frame(revealing: ids[1]) == nil)
    #expect(state.scrollSizing.anchor == ids[2])
    #expect(state.scrollSizing.widths[ids[1]] == 0.7)
    state.select(.scrolling)
    input.windows = ids
    #expect(state.arrange(input, in: space, focus: ids[1]) == before)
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
    #expect(
      state.arrange(input(), focus: ids[3]).tiles.map(\.window) == [ids[2], ids[3], ids[4]])
    // Close the viewport's first column, then the focused one.
    model.remove(ids[2])
    var focus = model.focusTarget
    var result = state.arrange(input(), focus: focus)
    #expect(shown(result, input(), focus: focus) == [ids[1], ids[3], ids[4]])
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
    var resizing = input()
    state.resize(ids[3], axis: .columns, by: 200, in: &resizing)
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
    // Columns at least 900 wide: the laptop shows them at that minimum, the external wider.
    let minimums = Dictionary(uniqueKeysWithValues: ids.map { ($0, CGSize(width: 900, height: 0)) })
    let big = LayoutInput(bounds: external, gap: 10, windows: ids, minimums: minimums)
    let small = LayoutInput(bounds: laptop, gap: 10, windows: ids, minimums: minimums)
    state.follow(big, focus: ids[6])
    let before = state.arrange(big, focus: ids[6])
    let wide = shown(before, big, focus: ids[6])
    // Collapse onto the laptop: same order, focus still shown between both neighbours.
    state.follow(small, focus: ids[6])
    let collapsed = state.arrange(small, focus: ids[6])
    let narrow = shown(collapsed, small, focus: ids[6])
    #expect(wide == [ids[5], ids[6], ids[7]] && narrow == wide)
    #expect(collapsed.tiles.allSatisfy { $0.frame.width == 900 })
    // And back: the wide display shows the row as before.
    state.follow(big, focus: ids[6])
    #expect(state.arrange(big, focus: ids[6]) == before)
    // Floats are kept reachable and never become columns.
    let floated = LayoutInput(
      bounds: laptop, windows: ids, floating: [ids[2]],
      frames: [ids[2]: CGRect(x: 5000, y: 5000, width: 400, height: 300)])
    let result = state.arrange(floated, focus: ids[2])
    _ = shown(result, floated, focus: ids[2])
    #expect(!result.tiles.map(\.window).contains(ids[2]))
  }

  @Test(arguments: [50, 40, 33])
  func offViewportWindowsAreConcealedClearOfAdjacentDisplays(width: Int) {
    let ids = windows(6)
    let screens = [screen(1, laptop), screen(2, external)]
    // Concealed windows of the laptop Space start where they were last shown.
    let server = Server(
      Dictionary(
        uniqueKeysWithValues: ids.map { ($0, CGRect(x: 100, y: 100, width: 700, height: 800)) }))
    var concealer = Concealer()
    var state = SpaceLayoutState(layout: .scrolling)
    var input = LayoutInput(bounds: screens[0].visible, gap: 8, windows: ids)
    input.preferences.scrollingWidth = width
    (input.displayLeft, input.displayRight) = screens[0].neighbours(in: screens)
    for focus in ids + ids.reversed() {
      state.follow(input, focus: focus)
      let result = state.arrange(input, focus: focus)
      let report = concealer.switchSpaces(
        conceal: result.overflow, reveal: result.tiles.map(\.window), screens: screens,
        client: server,
        targets: Dictionary(uniqueKeysWithValues: result.tiles.map { ($0.window, $0.frame) }))
      #expect(report.failure == nil)
      for tile in result.tiles {
        // A revealed strip lands straight at its tile, even hanging mostly off the display.
        if report.revealed.contains(tile.window) {
          #expect(server.frames[tile.window] == tile.frame)
        }
        server.frames[tile.window] = tile.frame
        #expect(tile.frame.intersects(screens[0].visible))
        #expect(!tile.frame.intersects(screens[1].frame), "column spills onto the neighbour")
      }
      for window in result.overflow {
        #expect(Concealer.exposure(server.frames[window]!, on: screens) <= Concealer.maxExposure)
      }
      #expect(Set(concealer.concealed.keys) == Set(result.overflow))
    }
  }
}
