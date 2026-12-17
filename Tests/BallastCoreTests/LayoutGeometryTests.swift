import BallastCore
import CoreGraphics
import Testing

private func windows(_ count: Int) -> [WindowID] {
  (0..<count).map { WindowID(pid: 100, number: $0) }
}

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let menuBar = EdgeInsets(top: 30)

/// Checks what every layout must guarantee, for any input. Later layouts reuse it:
/// each window appears exactly once and in Space order; tiles are whole-point, positive,
/// inside the work area, non-overlapping and at least their minimum when the work area
/// allows; floats are reachable; every overflow window can be revealed on screen.
/// With `strips` (Scrolling), tiles may hang off a display edge no other display touches,
/// and may stack under the raised window.
func expectUsable(
  _ result: Arrangement, _ input: LayoutInput, strips: Bool = false,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  let area = result.workArea
  let placed = result.tiles.map(\.window) + result.floats.map(\.window) + result.overflow
  #expect(
    placed.count == Set(placed).count, "a window is placed twice", sourceLocation: sourceLocation)
  #expect(
    Set(placed) == Set(input.windows), "placed windows differ from the Space",
    sourceLocation: sourceLocation)
  for group in [result.tiles.map(\.window), result.floats.map(\.window), result.overflow] {
    #expect(
      group == input.windows.filter(group.contains), "order changed", sourceLocation: sourceLocation
    )
  }
  #expect(
    input.floating.isSubset(of: Set(result.floats.map(\.window))), sourceLocation: sourceLocation)
  #expect(area.width >= 0 && area.height >= 0, sourceLocation: sourceLocation)
  #expect(input.bounds.contains(area) || area.isEmpty, sourceLocation: sourceLocation)

  for (i, tile) in result.tiles.enumerated() {
    let f = tile.frame
    let m = input.minimum(of: tile.window)
    #expect(f.width > 0 && f.height > 0, "empty tile \(f)", sourceLocation: sourceLocation)
    if strips {
      #expect(
        f.intersects(area) && f.minY >= area.minY && f.maxY <= area.maxY
          && (!input.displayLeft || f.minX >= area.minX)
          && (!input.displayRight || f.maxX <= area.maxX),
        "tile \(f) leaves \(area)", sourceLocation: sourceLocation)
    } else {
      #expect(area.contains(f), "tile \(f) outside \(area)", sourceLocation: sourceLocation)
    }
    #expect(f == f.integral, "tile \(f) not on whole points", sourceLocation: sourceLocation)
    #expect(
      f.width >= min(m.width, area.width), "tile \(f) narrower than \(m)",
      sourceLocation: sourceLocation)
    #expect(
      f.height >= min(m.height, area.height), "tile \(f) shorter than \(m)",
      sourceLocation: sourceLocation)
    for other in result.tiles[(i + 1)...] {
      if strips && (tile.window == result.raised || other.window == result.raised) { continue }
      let overlap = f.intersection(other.frame)
      #expect(
        overlap.isNull || overlap.width * overlap.height == 0, "tiles overlap",
        sourceLocation: sourceLocation)
    }
  }
  for float in result.floats {
    let f = float.frame
    #expect(f.width > 0 && f.height > 0, sourceLocation: sourceLocation)
    #expect(
      LayoutGeometry.reachable(f, in: area, minimum: input.minimum(of: float.window)) == f,
      "float \(f) unreachable in \(area)", sourceLocation: sourceLocation)
  }
  for window in result.overflow {
    let f = result.frame(revealing: window)
    #expect(
      f != nil && f!.width > 0 && f!.height > 0 && area.contains(f!), sourceLocation: sourceLocation
    )
  }
}

@Suite struct LayoutGeometryTests {
  @Test func workAreaRemovesReservedInsetsAndGap() {
    let (area, gap) = LayoutGeometry.workArea(bounds: laptop, reserved: menuBar, gap: 10)
    #expect(gap == 10)
    #expect(area == CGRect(x: 10, y: 40, width: 1420, height: 850))
  }

  @Test func outerAndInnerGapsAreIndependent() {
    let (area, gap) = LayoutGeometry.workArea(
      bounds: laptop, reserved: menuBar, gap: 4, outerGap: 20)
    #expect(gap == 4)
    #expect(area == CGRect(x: 20, y: 50, width: 1400, height: 830))
    let (flush, innerOnly) = LayoutGeometry.workArea(
      bounds: laptop, reserved: menuBar, gap: 6, outerGap: 0)
    #expect(innerOnly == 6)
    #expect(flush == CGRect(x: 0, y: 30, width: 1440, height: 870))
    let (_, zeroInner) = LayoutGeometry.workArea(
      bounds: laptop, reserved: menuBar, gap: 0, outerGap: 12)
    #expect(zeroInner == 0)
  }

  @Test func layoutInputOuterGapDefaultsToGapUntilSet() {
    var input = LayoutInput(bounds: laptop, gap: 8, windows: [])
    #expect(input.outerGap == 8)
    input.gap = 3
    #expect(input.outerGap == 3)
    input.outerGap = 0
    input.gap = 9
    #expect(input.outerGap == 0)
  }

  @Test func tilesUseOuterGapAtEdgesAndInnerGapBetween() throws {
    let input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), gap: 4, outerGap: 20,
      windows: [WindowID(pid: 1, number: 1), WindowID(pid: 1, number: 2)])
    let tiles = BSPLayout.arrange(input).tiles.map(\.frame)
    try #require(tiles.count == 2)
    #expect(tiles.map(\.minX).min() == 20 && tiles.map(\.maxX).max() == 980)
    #expect(tiles.map(\.minY).min() == 20 && tiles.map(\.maxY).max() == 780)
    let (a, b) = (tiles[0], tiles[1])
    #expect(abs(b.minX - a.maxX) == 4 || abs(b.minY - a.maxY) == 4)
  }

  @Test func reservedInsetsThatLeaveNoRoomAreDropped() {
    let (area, _) = LayoutGeometry.workArea(
      bounds: CGRect(x: 0, y: 0, width: 300, height: 200),
      reserved: EdgeInsets(top: 100, bottom: 80),
      gap: 0)
    #expect(area == CGRect(x: 0, y: 0, width: 300, height: 200))
  }

  @Test func splitHasNoRoundingDrift() {
    let thirds = LayoutGeometry.split(origin: 0, length: 1000, minimums: [0, 0, 0], gap: 0)
    #expect(thirds.map(\.length) == [333, 334, 333])
    for count in 1...13 {
      let parts = LayoutGeometry.split(
        origin: 17, length: 1001, minimums: Array(repeating: 1, count: count), gap: 7)
      #expect(parts.first?.origin == 17)
      #expect(parts.last.map { $0.origin + $0.length } == 1018)
      for (a, b) in zip(parts, parts.dropFirst()) { #expect(a.origin + a.length + 7 == b.origin) }
      for p in parts { #expect(p.length == p.length.rounded() && p.length > 0) }
    }
  }

  @Test func splitHonorsDifferingMinimums() {
    let parts = LayoutGeometry.split(origin: 0, length: 900, minimums: [40, 500, 40], gap: 0)
    #expect(parts.map(\.length) == [200, 500, 200])
    #expect(LayoutGeometry.fitCount(900, minimums: [400, 400, 400], gap: 10) == 2)
    #expect(LayoutGeometry.fitCount(100, minimums: [400, 400], gap: 10) == 1)
    #expect(LayoutGeometry.fitCount(100, minimums: [], gap: 10) == 0)
  }

  @Test func stackOfZeroWindowsIsEmpty() {
    let input = LayoutInput(bounds: laptop, windows: [])
    let result = StackLayout.arrange(input)
    #expect(result.tiles.isEmpty && result.floats.isEmpty && result.overflow.isEmpty)
    expectUsable(result, input)
  }

  @Test func stackOfOneWindowFillsTheWorkArea() {
    let input = LayoutInput(bounds: laptop, reserved: menuBar, gap: 10, windows: windows(1))
    let result = StackLayout.arrange(input)
    #expect(
      result.tiles == [WindowFrame(windows(1)[0], CGRect(x: 10, y: 40, width: 1420, height: 850))])
    expectUsable(result, input)
  }

  @Test func stackOfTwoWindowsSplitsAtTheRatio() {
    let w = windows(2)
    let input = LayoutInput(bounds: laptop, reserved: menuBar, gap: 10, windows: w)
    let half = StackLayout.arrange(input)
    #expect(
      half.tiles == [
        WindowFrame(w[0], CGRect(x: 10, y: 40, width: 705, height: 850)),
        WindowFrame(w[1], CGRect(x: 725, y: 40, width: 705, height: 850)),
      ])
    expectUsable(half, input)
    let wide = StackLayout.arrange(input, primaryRatio: 0.7)
    #expect(wide.tiles.map(\.frame.width) == [987, 423])
    expectUsable(wide, input)
  }

  @Test func stackOfManyWindowsStacksTheColumnEvenly() {
    let w = windows(7)
    let input = LayoutInput(bounds: laptop, reserved: menuBar, gap: 10, windows: w)
    let result = StackLayout.arrange(input)
    #expect(result.tiles.map(\.window) == w)
    #expect(result.overflow.isEmpty)
    let column = result.tiles.dropFirst().map(\.frame)
    #expect(Set(column.map(\.minX)).count == 1)
    #expect(column.first?.minY == 40 && column.last?.maxY == 890)
    #expect(column.map(\.height).max()! - column.map(\.height).min()! <= 1)
    expectUsable(result, input)
  }

  @Test func stackResizeKeepsBothSidesAboveTheirMinimums() {
    let w = windows(3)
    let input = LayoutInput(
      bounds: laptop, windows: w,
      minimums: [w[0]: CGSize(width: 600, height: 0), w[2]: CGSize(width: 500, height: 0)])
    for ratio in [-1, 0, 0.2, 0.5, 0.95, 1, 7, .nan] as [CGFloat] {
      let result = StackLayout.arrange(input, primaryRatio: ratio)
      #expect(result.tiles.count == 3)
      #expect(result.tiles[0].frame.width >= 600)
      #expect(result.tiles[1].frame.width >= 500)
      expectUsable(result, input)
    }
  }

  @Test func stackColumnHonorsDifferingMinimumHeights() {
    let w = windows(4)
    let input = LayoutInput(
      bounds: laptop, windows: w, minimums: [w[2]: CGSize(width: 300, height: 600)])
    let result = StackLayout.arrange(input)
    #expect(result.tiles.map(\.frame.height) == [900, 150, 600, 150])
    expectUsable(result, input)
  }

  @Test func windowsThatCannotFitOverflowAndStayReachable() {
    let w = windows(6)
    let big = Dictionary(uniqueKeysWithValues: w.map { ($0, CGSize(width: 400, height: 300)) })
    let input = LayoutInput(bounds: laptop, windows: w, minimums: big)
    let result = StackLayout.arrange(input)
    #expect(result.tiles.map(\.window) == Array(w[0...3]))
    #expect(result.overflow == Array(w[4...]))
    #expect(result.frame(revealing: w[5]) == result.workArea)
    expectUsable(result, input)
  }

  @Test func tinyBoundsKeepEveryWindowReachable() {
    for bounds in [
      CGRect(x: 0, y: 0, width: 300, height: 200), CGRect(x: 50, y: 50, width: 90, height: 60),
      CGRect(x: 0, y: 0, width: 1, height: 1),
    ] {
      for count in [1, 2, 5] {
        let w = windows(count)
        let mins = Dictionary(uniqueKeysWithValues: w.map { ($0, CGSize(width: 250, height: 180)) })
        let input = LayoutInput(
          bounds: bounds, reserved: menuBar, gap: 12, windows: w, floating: [w[count - 1]],
          minimums: mins,
          frames: [w[count - 1]: CGRect(x: -900, y: -900, width: 800, height: 600)])
        let result = StackLayout.arrange(input)
        expectUsable(result, input)
        expectUsable(FloatingLayout.arrange(input), input)
      }
    }
  }

  @Test func floatedWindowsKeepTheirFramesInStack() {
    let w = windows(4)
    let placed = CGRect(x: 300, y: 200, width: 500, height: 400)
    let input = LayoutInput(
      bounds: laptop, windows: w, floating: [w[1], w[3]],
      frames: [w[1]: placed, w[3]: CGRect(x: 5000, y: 3000, width: 2000, height: 50)])
    let result = StackLayout.arrange(input)
    #expect(result.tiles.map(\.window) == [w[0], w[2]])
    #expect(
      result.floats == [
        WindowFrame(w[1], placed), WindowFrame(w[3], CGRect(x: 0, y: 850, width: 1440, height: 50)),
      ])
    expectUsable(result, input)
  }

  @Test func floatingIsPerWindowAndIndependentOfTheSpaceLayout() {
    var model = SpaceModel(names: ["One"])
    let w = windows(3)
    for window in w { model.adopt(window) }
    model.setFloating(w[1], true)
    let space = model.space(model.spaceOrder[0])!
    let input = LayoutInput(bounds: laptop, windows: space.windows, floating: space.floating)
    #expect(StackLayout.arrange(input).tiles.map(\.window) == [w[0], w[2]])
    #expect(FloatingLayout.arrange(input).floats.map(\.window) == w)
    #expect(model.space(model.spaceOrder[0])?.windows == w)
  }

  @Test func floatingLeavesReachableFramesAloneAndRescuesTheRest() {
    let w = windows(3)
    let partlyOff = CGRect(x: -400, y: 100, width: 600, height: 400)
    let input = LayoutInput(
      bounds: laptop, reserved: menuBar, windows: w,
      frames: [w[0]: partlyOff, w[1]: CGRect(x: 100, y: 5, width: 600, height: 400)])
    let result = FloatingLayout.arrange(input)
    #expect(result.tiles.isEmpty && result.overflow.isEmpty)
    #expect(result.floats[0].frame == partlyOff)
    #expect(result.floats[1].frame == CGRect(x: 100, y: 30, width: 600, height: 400))
    #expect(result.workArea.contains(result.floats[2].frame))
    expectUsable(result, input)
  }

  @Test func changedWorkAreaRecomputesTilesAndPullsFloatsBack() {
    let w = windows(4)
    let external = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    let float = CGRect(x: 1800, y: 900, width: 700, height: 500)
    var input = LayoutInput(
      bounds: external, reserved: menuBar, gap: 8, windows: w, floating: [w[3]],
      frames: [w[3]: float])
    let docked = StackLayout.arrange(input)
    #expect(docked.floats.first?.frame == float)
    expectUsable(docked, input)

    input.bounds = laptop
    let undocked = StackLayout.arrange(input)
    #expect(undocked.tiles.map(\.window) == docked.tiles.map(\.window))
    #expect(undocked.floats.first?.frame == CGRect(x: 732, y: 392, width: 700, height: 500))
    expectUsable(undocked, input)
  }

  @Test func switchingBackFromFloatingPreservesOrder() {
    let w = windows(5)
    var input = LayoutInput(bounds: laptop, reserved: menuBar, gap: 10, windows: w)
    let stacked = StackLayout.arrange(input)

    // The user drags windows around while the Space is Floating.
    input.frames = Dictionary(uniqueKeysWithValues: stacked.tiles.map { ($0.window, $0.frame) })
    input.frames[w[0]] = CGRect(x: 900, y: 500, width: 300, height: 200)
    input.frames[w[4]] = CGRect(x: 20, y: 60, width: 900, height: 700)
    let floating = FloatingLayout.arrange(input)
    #expect(floating.floats.map(\.window) == w)
    #expect(floating.floats.map(\.frame) == w.map { input.frames[$0]! })
    expectUsable(floating, input)

    let restacked = StackLayout.arrange(input)
    #expect(restacked == stacked)
  }

  @Test func restoredFloatFollowsReachabilityAfterDisplayOrInsetChange() {
    let w = windows(2)
    let original = CGRect(x: 900, y: 610, width: 600, height: 400)
    let small = CGRect(x: 0, y: 0, width: 1024, height: 640)
    var centered = LayoutPreferences()
    centered.floatingCenterOnRecovery = true
    let cases: [(CGRect, EdgeInsets, LayoutPreferences, CGRect)] = [
      (small, menuBar, LayoutPreferences(), CGRect(x: 416, y: 232, width: 600, height: 400)),
      (small, menuBar, centered, CGRect(x: 212, y: 135, width: 600, height: 400)),
      (
        laptop, EdgeInsets(top: 30, bottom: 300), LayoutPreferences(),
        CGRect(x: 832, y: 192, width: 600, height: 400)
      ),
    ]
    for (bounds, reserved, preferences, expected) in cases {
      var input = LayoutInput(
        bounds: laptop, reserved: menuBar, gap: 8, windows: w,
        frames: [w[0]: original, w[1]: CGRect(x: 20, y: 60, width: 300, height: 200)],
        preferences: preferences)
      var state = SpaceLayoutState(layout: .floating)
      state.toggleMaximize(w[0], frame: original)
      state.restoreFrames(in: &input, members: w)
      let big = state.arrange(input, focus: w[0])
      #expect(parts(big.floats[0].frame) == parts(big.workArea))

      // The display shrinks while maximized; the enlarged frame is what the next pass reads.
      input.frames[w[0]] = big.workArea
      input.windows = [w[1]]
      state.focusChanged(to: w[1])
      state.restoreFrames(in: &input, members: w)
      input.windows = w
      (input.bounds, input.reserved) = (bounds, reserved)
      state.restoreFrames(in: &input, members: w)
      let restored = state.arrange(input, focus: w[1])
      #expect(parts(restored.floats[0].frame) == parts(expected))
      expectUsable(restored, input)
    }
  }
}
