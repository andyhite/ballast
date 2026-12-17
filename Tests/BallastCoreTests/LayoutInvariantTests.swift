import BallastCore
import CoreGraphics
import Testing

@Suite struct LayoutInvariantTests {
  @Test(arguments: 1...128)
  func geometry(seed: Int) {
    var state = UInt64(seed)
    func draw(_ limit: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1
      return Int(state >> 32) % limit
    }

    let windows = (0..<(2 + draw(11))).map { WindowID(pid: 100, number: $0) }
    let focus = windows[draw(windows.count)]
    let bounds = CGRect(
      x: draw(2000) - 1000, y: draw(800) - 400, width: 500 + draw(1800),
      height: 400 + draw(1000))
    var input = LayoutInput(
      bounds: bounds, reserved: EdgeInsets(top: CGFloat(draw(50))), gap: CGFloat(draw(24)),
      windows: windows)
    input.displayLeft = seed.isMultiple(of: 2)
    input.displayRight = seed % 4 < 2
    for window in windows {
      if window != focus && draw(5) == 0 { input.floating.insert(window) }
      input.minimums[window] = CGSize(width: draw(480), height: draw(300))
    }
    for layout in [LayoutName.stack, .grid, .bsp, .track, .scrolling] {
      var layoutState = SpaceLayoutState()
      layoutState.select(layout)
      let result = layoutState.arrange(input, focus: focus)
      expectUsable(result, input, strips: layout == .scrolling)
      if layout == .scrolling {
        let column = result.tiles.first { $0.window == focus }
        #expect(result.workArea.contains(column?.frame ?? .null))
      } else if result.tiles.count > 1 {
        for tile in result.tiles {
          let minimum = input.minimum(of: tile.window)
          #expect(tile.frame.width >= minimum.width && tile.frame.height >= minimum.height)
        }
      }
    }
  }

  @Test func nonFiniteGeometryIsMissing() {
    let windows = (0..<6).map { WindowID(pid: 100, number: $0) }
    let clean = LayoutInput(
      bounds: CGRect(x: -1200, y: 50, width: 1200, height: 800), gap: 8,
      windows: windows, floating: Set(windows.suffix(4)))
    for bad in [CGFloat.nan, .infinity, -.infinity] {
      var input = clean
      input.minimums[windows[0]] = CGSize(width: bad, height: 700)
      input.minimums[windows[1]] = CGSize(width: 900, height: bad)
      for window in input.tiled {
        #expect(input.minimum(of: window) == LayoutGeometry.minimumTile)
      }
      for (window, key) in zip(
        windows.suffix(4), [\CGRect.origin.x, \.origin.y, \.size.width, \.size.height])
      {
        var frame = CGRect(x: -800, y: 100, width: 200, height: 200)
        frame[keyPath: key] = bad
        input.frames[window] = frame
      }
      for layout in LayoutName.all {
        var state = SpaceLayoutState()
        state.select(layout)
        let result = state.arrange(input, focus: windows[0])
        #expect(result == state.arrange(clean, focus: windows[0]))
        for frame in (result.tiles + result.floats).map(\.frame) {
          #expect(frame.origin.x.isFinite && frame.origin.y.isFinite)
          #expect(frame.width.isFinite && frame.height.isFinite)
        }
      }
    }
  }
}
