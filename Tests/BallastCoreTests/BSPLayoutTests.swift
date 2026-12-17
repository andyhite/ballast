import BallastCore
import CoreGraphics
import Testing

private func windows(_ count: Int) -> [WindowID] {
  (0..<count).map { WindowID(pid: 300, number: $0) }
}

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let portrait = CGRect(x: 0, y: 0, width: 900, height: 1600)

private func frames(_ result: Arrangement) -> [CGRect] { result.tiles.map(\.frame) }

/// BSP guarantees on top of `expectUsable`: tiles are a Space-order prefix and, without
/// gaps, cover the work area exactly.
private func expectBSP(
  _ result: Arrangement, _ input: LayoutInput, sourceLocation: SourceLocation = #_sourceLocation
) {
  expectUsable(result, input, sourceLocation: sourceLocation)
  #expect(
    result.tiles.map(\.window) + result.overflow == input.tiled,
    "tiles are not a Space-order prefix", sourceLocation: sourceLocation)
  if input.gap == 0, !result.tiles.isEmpty {
    let covered = result.tiles.reduce(0) { $0 + $1.frame.width * $1.frame.height }
    #expect(
      covered == result.workArea.width * result.workArea.height, "holes or overlap",
      sourceLocation: sourceLocation)
  }
}

@Suite struct BSPLayoutTests {
  @Test func oddCountsSubdivideAcrossTheLongerSideFirst() {
    let three = BSPLayout.arrange(LayoutInput(bounds: laptop, windows: windows(3)))
    #expect(
      frames(three) == [
        CGRect(x: 0, y: 0, width: 720, height: 900),
        CGRect(x: 720, y: 0, width: 720, height: 450),
        CGRect(x: 720, y: 450, width: 720, height: 450),
      ])
    let five = BSPLayout.arrange(LayoutInput(bounds: laptop, windows: windows(5)))
    #expect(
      frames(five) == [
        CGRect(x: 0, y: 0, width: 720, height: 900),
        CGRect(x: 720, y: 0, width: 720, height: 450),
        CGRect(x: 720, y: 450, width: 360, height: 450),
        CGRect(x: 1080, y: 450, width: 360, height: 225),
        CGRect(x: 1080, y: 675, width: 360, height: 225),
      ])
    let tall = BSPLayout.arrange(LayoutInput(bounds: portrait, windows: windows(3)))
    #expect(
      frames(tall) == [
        CGRect(x: 0, y: 0, width: 900, height: 800),
        CGRect(x: 0, y: 800, width: 450, height: 800),
        CGRect(x: 450, y: 800, width: 450, height: 800),
      ])
    for bounds in [laptop, portrait] {
      for gap: CGFloat in [0, 10] {
        for count in 0...9 {
          let input = LayoutInput(
            bounds: bounds, reserved: EdgeInsets(top: 30), gap: gap, windows: windows(count))
          expectBSP(BSPLayout.arrange(input), input)
        }
      }
    }
  }

  @Test func insertionSplitsOnlyTheLastPaneWhereverTheWindowGoes() {
    for bounds in [laptop, portrait] {
      for count in 1...7 {
        let before = BSPLayout.arrange(LayoutInput(bounds: bounds, windows: windows(count)))
        let appended = LayoutInput(bounds: bounds, windows: windows(count + 1))
        let after = BSPLayout.arrange(appended)
        expectBSP(after, appended)
        #expect(frames(after).prefix(count - 1) == frames(before).prefix(count - 1))
        #expect(frames(after).suffix(2).reduce(CGRect.null) { $0.union($1) } == frames(before).last)
        // Inserting anywhere else in the order gives the same panes; windows shift along.
        var order = windows(count)
        order.insert(WindowID(pid: 301, number: 0), at: count / 2)
        let middle = LayoutInput(bounds: bounds, windows: order)
        let inserted = BSPLayout.arrange(middle)
        expectBSP(inserted, middle)
        #expect(frames(inserted) == frames(after))
        #expect(inserted.tiles.map(\.window) == order)
      }
    }
  }

  @Test func removalCollapsesThePaneWithoutHoles() {
    let sizing = BSPLayout.Sizing(ratios: [0.3, 0.7, 0.4, 0.6])
    for bounds in [laptop, portrait] {
      for removed in 0..<5 {
        var order = windows(5)
        order.remove(at: removed)
        let input = LayoutInput(bounds: bounds, windows: order)
        let result = BSPLayout.arrange(input, sizing: sizing)
        expectBSP(result, input)
        #expect(result.tiles.map(\.window) == order)
        #expect(
          frames(result)
            == frames(
              BSPLayout.arrange(LayoutInput(bounds: bounds, windows: windows(4)), sizing: sizing)))
      }
    }
    // The last window's removal hands its space back to the pane it was split from.
    let two = BSPLayout.arrange(LayoutInput(bounds: laptop, windows: windows(2)))
    let one = BSPLayout.arrange(LayoutInput(bounds: laptop, windows: windows(1)))
    #expect(frames(one) == [frames(two)[0].union(frames(two)[1])])
  }

  @Test func swapExchangesPanesAndLeavesTheRest() {
    let sizing = BSPLayout.Sizing(ratios: [0.6, 0.4, 0.5])
    for bounds in [laptop, portrait] {
      let order = windows(4)
      var swapped = order
      swapped.swapAt(1, 3)
      let before = BSPLayout.arrange(LayoutInput(bounds: bounds, windows: order), sizing: sizing)
      let input = LayoutInput(bounds: bounds, windows: swapped)
      let after = BSPLayout.arrange(input, sizing: sizing)
      expectBSP(after, input)
      for window in order {
        let expected = before.frame(
          revealing: window == order[1] ? order[3] : window == order[3] ? order[1] : window)
        #expect(after.frame(revealing: window) == expected)
      }
    }
  }

  @Test func resizeStopsAtMinimumSizeNeighbours() {
    let w = windows(3)
    // Landscape: 0 | (1 / 2). Window 1 needs 600 wide, 700 tall.
    let input = LayoutInput(
      bounds: laptop, windows: w, minimums: [w[1]: CGSize(width: 600, height: 700)])
    var sizing = BSPLayout.resize(.init(), input, window: w[0], axis: .columns, by: 1000)
    var result = BSPLayout.arrange(input, sizing: sizing)
    expectBSP(result, input)
    #expect(result.frame(revealing: w[0])?.width == 840)
    #expect(result.frame(revealing: w[1])?.width == 600)
    // Growing the right column moves the same divider back; it stops at window 0's minimum.
    sizing = BSPLayout.resize(sizing, input, window: w[2], axis: .columns, by: 5000)
    result = BSPLayout.arrange(input, sizing: sizing)
    #expect(result.frame(revealing: w[0])?.width == LayoutGeometry.minimumTile.width)
    // Window 2 grows upward into window 1, which keeps its 700pt.
    sizing = BSPLayout.resize(sizing, input, window: w[2], axis: .rows, by: 1000)
    result = BSPLayout.arrange(input, sizing: sizing)
    expectBSP(result, input)
    #expect(result.frame(revealing: w[1])?.height == 700)
    #expect(result.frame(revealing: w[2])?.height == 200)
    // Window 0 spans the full height: no divider applies.
    #expect(BSPLayout.resize(sizing, input, window: w[0], axis: .rows, by: 50) == sizing)

    // Portrait: 0 / (1 | 2), with gaps. Window 1 needs 1000 tall and 500 wide.
    let tall = LayoutInput(
      bounds: portrait, gap: 10, windows: w, minimums: [w[1]: CGSize(width: 500, height: 1000)])
    var tallSizing = BSPLayout.resize(.init(), tall, window: w[0], axis: .rows, by: 2000)
    var tallResult = BSPLayout.arrange(tall, sizing: tallSizing)
    expectBSP(tallResult, tall)
    #expect(tallResult.frame(revealing: w[1])?.height == 1000)
    tallSizing = BSPLayout.resize(tallSizing, tall, window: w[2], axis: .columns, by: 2000)
    tallResult = BSPLayout.arrange(tall, sizing: tallSizing)
    expectBSP(tallResult, tall)
    #expect(tallResult.frame(revealing: w[1])?.width == 500)
    #expect(tallResult.frame(revealing: w[2])!.maxX == tallResult.workArea.maxX)
  }

  @Test func edgeResizeHoldsTheOppositeDividerAndClamps() {
    let w = windows(4)
    let input = LayoutInput(bounds: laptop, windows: w)
    // 0 | (1 / (2 | 3)): window 2 sits between dividers 0 (x 576) and 2 (x 1008).
    let sizing = BSPLayout.Sizing(ratios: [0.4])
    func frame(_ s: BSPLayout.Sizing, _ i: Int) -> CGRect {
      BSPLayout.arrange(input, sizing: s).frame(revealing: w[i])!
    }
    func resize(_ i: Int, _ axis: BSPLayout.Axis, by delta: CGFloat, _ edge: ResizeEdge?)
      -> BSPLayout.Sizing
    {
      BSPLayout.resize(sizing, input, window: w[i], axis: axis, by: delta, edge: edge)
    }
    let grown = resize(2, .columns, by: 100, .leading)
    expectBSP(BSPLayout.arrange(input, sizing: grown), input)
    #expect(frame(grown, 2) == CGRect(x: 476, y: 450, width: 532, height: 450))
    #expect(frame(grown, 3) == frame(sizing, 3), "the opposite divider holds")
    // The keys still move window 2's own divider.
    #expect(frame(resize(2, .columns, by: 100, nil), 2).maxX == 1108)
    // Shrinking stops at window 2's minimum, growing at window 0's; divider 2 holds.
    let shrunk = resize(2, .columns, by: -1000, .leading)
    #expect(frame(shrunk, 2) == CGRect(x: 968, y: 450, width: 40, height: 450))
    let wide = resize(2, .columns, by: 1000, .leading)
    #expect(frame(wide, 0).width == 40 && frame(wide, 2).maxX == 1008)
    #expect(frame(shrunk, 3) == frame(sizing, 3) && frame(wide, 3) == frame(sizing, 3))
    // Outer edges have no divider.
    #expect(resize(0, .columns, by: 50, .leading) == sizing)
    #expect(resize(3, .columns, by: 50, .trailing) == sizing)
    #expect(resize(0, .rows, by: 50, .trailing) == sizing)
  }

  @Test func repeatedLayoutAndResizeAreStable() {
    for bounds in [laptop, portrait] {
      let input = LayoutInput(bounds: bounds, gap: 8, windows: windows(6))
      // Ratios leave every divider 37pt from its limits, so growing then shrinking is exact.
      let sizing = BSPLayout.Sizing(ratios: [0.37, 0.61, 0.5, 0.25, 0.7])
      let first = BSPLayout.arrange(input, sizing: sizing)
      #expect(BSPLayout.arrange(input, sizing: sizing) == first)
      for window in input.windows {
        for axis: BSPLayout.Axis in [.columns, .rows] {
          for edge: ResizeEdge? in [nil, .leading, .trailing] {
            let still = BSPLayout.resize(
              sizing, input, window: window, axis: axis, by: 0, edge: edge)
            #expect(BSPLayout.arrange(input, sizing: still) == first)
            let grown = BSPLayout.resize(
              sizing, input, window: window, axis: axis, by: 37, edge: edge)
            let back = BSPLayout.resize(
              grown, input, window: window, axis: axis, by: -37, edge: edge)
            #expect(BSPLayout.arrange(input, sizing: back) == first)
          }
        }
      }
    }
  }

  @Test func windowsThatCannotFitOverflowAndStayReachable() {
    let big = CGSize(width: 600, height: 500)
    let w = windows(5)
    let input = LayoutInput(
      bounds: laptop, windows: w, minimums: Dictionary(uniqueKeysWithValues: w.map { ($0, big) }))
    let result = BSPLayout.arrange(input)
    expectBSP(result, input)
    #expect(result.tiles.map(\.window) == Array(w[..<2]))
    #expect(result.overflow == Array(w[2...]))
    // Resizing beside overflowed windows still respects the minimums on screen.
    let sizing = BSPLayout.resize(.init(), input, window: w[0], axis: .columns, by: 2000)
    expectBSP(BSPLayout.arrange(input, sizing: sizing), input)
    #expect(BSPLayout.arrange(input, sizing: sizing).frame(revealing: w[1])?.width == 600)
    #expect(BSPLayout.resize(.init(), input, window: w[4], axis: .columns, by: 50) == .init())

    for bounds in [
      CGRect(x: 0, y: 0, width: 300, height: 200), CGRect(x: 0, y: 0, width: 200, height: 300),
    ] {
      let tiny = LayoutInput(
        bounds: bounds, gap: 10, windows: windows(9), floating: [windows(9)[4]])
      expectBSP(BSPLayout.arrange(tiny), tiny)
    }
  }

  @Test func sessionStateKeepsBSPSizingAcrossMonocle() {
    let input = LayoutInput(bounds: laptop, windows: windows(4))
    var state = SpaceLayoutState(layout: .bsp)
    let sizing = BSPLayout.resize(
      state.bspSizing, input, window: windows(4)[0], axis: .columns, by: 200)
    var live = input
    #expect(state.resize(windows(4)[0], axis: .columns, by: 200, in: &live))
    #expect(state.bspSizing == sizing)
    let resized = state.arrange(input, focus: nil)
    #expect(resized == BSPLayout.arrange(input, sizing: sizing))
    #expect(resized.tiles[0].frame.width == 920)
    state.select(.monocle)
    state.select(.bsp)
    #expect(state.layout == .bsp)
    #expect(state.arrange(input, focus: nil) == resized)
  }

  @Test func ratioPreferenceSizesEveryUnresizedDividerAndManualOverridesSurvive() {
    let w = windows(3)
    func input(_ ratio: Int, minimums: [WindowID: CGSize] = [:]) -> LayoutInput {
      var p = LayoutPreferences()
      p.bspRatio = ratio
      return LayoutInput(bounds: laptop, windows: w, minimums: minimums, preferences: p)
    }
    // Nested: 30% of the width, then 30% of the remaining pane's height.
    let defaults = frames(BSPLayout.arrange(input(30)))
    #expect(defaults[0].width == 432)
    #expect(defaults[1].height == 270)
    // Resizing the later divider keeps the earlier one following the preference.
    let sizing = BSPLayout.resize(.init(), input(30), window: w[1], axis: .rows, by: 100)
    let after = frames(BSPLayout.arrange(input(60), sizing: sizing))
    #expect(after[0].width == 864)
    #expect(after[1].height == 370)
    // A manually moved divider ignores later preference changes.
    let moved = BSPLayout.resize(.init(), input(30), window: w[0], axis: .columns, by: 100)
    #expect(frames(BSPLayout.arrange(input(70), sizing: moved))[0].width == 532)
    // Minimums win over the preference; out-of-range values clamp.
    let wide = [w[0]: CGSize(width: 900, height: 0)]
    #expect(frames(BSPLayout.arrange(input(20, minimums: wide)))[0].width == 900)
    #expect(frames(BSPLayout.arrange(input(5)))[0].width == 288)
  }
}
