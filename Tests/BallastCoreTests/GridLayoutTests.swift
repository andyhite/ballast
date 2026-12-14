import BallastCore
import CoreGraphics
import Testing

private func windows(_ count: Int) -> [WindowID] {
  (0..<count).map { WindowID(pid: 200, number: $0) }
}

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let portrait = CGRect(x: 0, y: 0, width: 900, height: 1600)
private let squareDisplay = CGRect(x: 0, y: 0, width: 1200, height: 1200)

private func shape(_ count: Int, _ bounds: CGRect) -> (Int, Int) {
  let s = GridLayout.shape(LayoutInput(bounds: bounds, windows: windows(count)))
  #expect(s.count == count)
  return (s.columns, s.rows)
}

/// Grid-specific guarantees on top of `expectUsable`: tiles are a Space-order prefix and
/// read row by row in that order, and without gaps they cover the work area exactly.
private func expectGrid(
  _ result: Arrangement, _ input: LayoutInput, sourceLocation: SourceLocation = #_sourceLocation
) {
  expectUsable(result, input, sourceLocation: sourceLocation)
  let tiled = input.tiled
  #expect(
    result.tiles.map(\.window) + result.overflow == tiled, "tiles are not a Space-order prefix",
    sourceLocation: sourceLocation)
  let reading = result.tiles.sorted {
    ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX)
  }
  #expect(
    reading == result.tiles, "row-major order permutes windows", sourceLocation: sourceLocation)
  if input.gap == 0, !result.tiles.isEmpty {
    let covered = result.tiles.reduce(0) { $0 + $1.frame.width * $1.frame.height }
    #expect(
      covered == result.workArea.width * result.workArea.height, "holes or overlap",
      sourceLocation: sourceLocation)
  }
}

@Suite struct GridLayoutTests {
  @Test func oneWindowFillsTheWorkArea() {
    let input = LayoutInput(
      bounds: laptop, reserved: EdgeInsets(top: 30), gap: 10, windows: windows(1))
    let result = GridLayout.arrange(input)
    #expect(result.tiles == [WindowFrame(windows(1)[0], result.workArea)])
    expectGrid(result, input)
  }

  @Test func squareCountsMakeSquareGrids() {
    #expect(shape(4, squareDisplay) == (2, 2))
    #expect(shape(9, squareDisplay) == (3, 3))
    #expect(shape(16, squareDisplay) == (4, 4))
    #expect(shape(4, laptop) == (2, 2))
    #expect(shape(9, laptop) == (3, 3))
    for count in [4, 9, 16] {
      let input = LayoutInput(bounds: squareDisplay, windows: windows(count))
      let result = GridLayout.arrange(input)
      #expect(Set(result.tiles.map(\.frame.size)).count == 1, "square grid is uneven")
      expectGrid(result, input)
    }
  }

  @Test func primeCountsFillAPartialLastRowAcrossTheWidth() {
    #expect(shape(2, laptop) == (2, 1))
    #expect(shape(3, laptop) == (3, 1))
    #expect(shape(5, laptop) == (3, 2))
    #expect(shape(7, laptop) == (4, 2))
    for count in [2, 3, 5, 7, 11, 13] {
      let input = LayoutInput(bounds: laptop, windows: windows(count))
      let result = GridLayout.arrange(input)
      let s = GridLayout.shape(input)
      let last = result.tiles.suffix(s.lastRow).map(\.frame)
      #expect(last.first?.minX == result.workArea.minX && last.last?.maxX == result.workArea.maxX)
      #expect(last.map(\.width).max()! - last.map(\.width).min()! <= 1)
      expectGrid(result, input)
    }
    // 5 windows: three on top, two sharing the width below.
    let five = GridLayout.arrange(LayoutInput(bounds: laptop, windows: windows(5)))
    #expect(five.tiles.map(\.frame.width) == [480, 480, 480, 720, 720])
  }

  @Test func wideAndTallDisplaysTurnTheGrid() {
    #expect(shape(2, laptop) == (2, 1))
    #expect(shape(2, portrait) == (1, 2))
    #expect(shape(6, laptop) == (3, 2))
    #expect(shape(6, portrait) == (2, 3))
    let ultrawide = CGRect(x: 0, y: 0, width: 3440, height: 1440)
    #expect(shape(4, ultrawide) == (4, 1))
    for bounds in [laptop, portrait, ultrawide] {
      for count in 1...13 {
        let input = LayoutInput(bounds: bounds, windows: windows(count))
        expectGrid(GridLayout.arrange(input), input)
      }
    }
  }

  @Test func noRoundingDriftOnAwkwardSizes() {
    for bounds in [
      CGRect(x: 3, y: 7, width: 1001, height: 777),
      CGRect(x: -1920, y: 0, width: 1919, height: 1081),
    ] {
      for count in 1...17 {
        let input = LayoutInput(bounds: bounds, windows: windows(count))
        let result = GridLayout.arrange(input)
        expectGrid(result, input)
        let s = GridLayout.shape(input)
        // Columns line up across full rows and every row ends at the work area's edge.
        let full = s.lastRow == s.columns ? s.rows : s.rows - 1
        for c in 0..<s.columns {
          let xs = (0..<full).map { result.tiles[$0 * s.columns + c].frame.minX }
          #expect(Set(xs).count == 1)
        }
        for r in 0..<s.rows {
          let end = min(s.count, (r + 1) * s.columns) - 1
          #expect(result.tiles[end].frame.maxX == result.workArea.maxX)
        }
        #expect(result.tiles.last?.frame.maxY == result.workArea.maxY)
      }
    }
  }

  @Test func verySmallScreensOverflowInOrderAndStayReachable() {
    for bounds in [
      CGRect(x: 0, y: 0, width: 300, height: 200), CGRect(x: 50, y: 50, width: 90, height: 60),
      CGRect(x: 0, y: 0, width: 1, height: 1),
    ] {
      for count in 1...9 {
        let w = windows(count)
        let mins = Dictionary(uniqueKeysWithValues: w.map { ($0, CGSize(width: 120, height: 90)) })
        let input = LayoutInput(
          bounds: bounds, reserved: EdgeInsets(top: 30), gap: 12, windows: w, minimums: mins)
        let result = GridLayout.arrange(input)
        #expect(!result.tiles.isEmpty)
        expectGrid(result, input)
      }
    }
  }

  @Test func windowsThatCannotFitOverflow() {
    let w = windows(6)
    let big = Dictionary(uniqueKeysWithValues: w.map { ($0, CGSize(width: 500, height: 400)) })
    let input = LayoutInput(bounds: laptop, windows: w, minimums: big)
    let result = GridLayout.arrange(input)
    #expect(result.tiles.map(\.window) == Array(w[0...3]))
    #expect(result.overflow == Array(w[4...]))
    #expect(result.frame(revealing: w[5]) == result.workArea)
    expectGrid(result, input)
  }

  @Test func differingMinimumsWidenTheirColumnAndRow() {
    let w = windows(4)
    let input = LayoutInput(
      bounds: laptop, windows: w, minimums: [w[3]: CGSize(width: 1000, height: 600)])
    let result = GridLayout.arrange(input)
    #expect(
      result.tiles.map(\.frame.size) == [
        CGSize(width: 440, height: 300), CGSize(width: 1000, height: 300),
        CGSize(width: 440, height: 600), CGSize(width: 1000, height: 600),
      ])
    expectGrid(result, input)
  }

  @Test func liveResizeKeepsOrderAndUsableTiles() {
    let w = windows(7)
    var input = LayoutInput(
      bounds: laptop, reserved: EdgeInsets(top: 30), gap: 8, windows: w, floating: [w[2]],
      minimums: [w[0]: CGSize(width: 300, height: 200)],
      frames: [w[2]: CGRect(x: 1200, y: 700, width: 400, height: 300)])
    var shapes = Set<[Int]>()
    var width: CGFloat = 2560
    while width >= 120 {
      input.bounds = CGRect(x: 0, y: 0, width: width, height: 1440 - width / 3)
      let result = GridLayout.arrange(input)
      expectGrid(result, input)
      let s = GridLayout.shape(input)
      shapes.insert([s.columns, s.rows, s.count])
      width -= 37
    }
    #expect(shapes.count > 2, "the grid never adapted to the resize")
  }

  @Test func shapeChangesNeverPermuteWindows() {
    var model = SpaceModel(names: ["One"])
    let w = windows(12)
    for count in 1...12 {
      model.adopt(w[count - 1])
      let space = model.space(model.spaceOrder[0])!
      for bounds in [laptop, portrait, squareDisplay] {
        let input = LayoutInput(bounds: bounds, gap: 6, windows: space.windows)
        expectGrid(GridLayout.arrange(input), input)
      }
    }
    #expect(model.space(model.spaceOrder[0])?.windows == w)
  }

  @Test func floatedWindowsStayOutOfTheGrid() {
    let w = windows(5)
    let placed = CGRect(x: 300, y: 200, width: 500, height: 400)
    let input = LayoutInput(bounds: laptop, windows: w, floating: [w[1]], frames: [w[1]: placed])
    let result = GridLayout.arrange(input)
    #expect(result.tiles.map(\.window) == [w[0], w[2], w[3], w[4]])
    #expect(result.floats == [WindowFrame(w[1], placed)])
    #expect(GridLayout.shape(input) == GridLayout.Shape(columns: 2, rows: 2, count: 4))
    expectGrid(result, input)
  }

  @Test func dividerResizeMovesOneBoundaryWithinMinimums() {
    let w = windows(6)
    let input = LayoutInput(
      bounds: laptop, windows: w, minimums: [w[1]: CGSize(width: 300, height: 0)])
    let even = GridLayout.arrange(input)
    #expect(even.tiles.prefix(3).map(\.frame.width) == [480, 480, 480])

    var sizing = GridLayout.resize(.init(), input, .columns, divider: 0, by: 100)
    let wider = GridLayout.arrange(input, sizing: sizing)
    #expect(wider.tiles.prefix(3).map(\.frame.width) == [580, 380, 480])
    #expect(wider.tiles[3...].map(\.frame.width) == [580, 380, 480])
    expectGrid(wider, input)

    // Column 1 stops at its 300pt minimum.
    sizing = GridLayout.resize(sizing, input, .columns, divider: 0, by: 500)
    #expect(
      GridLayout.arrange(input, sizing: sizing).tiles.prefix(3).map(\.frame.width) == [
        660, 300, 480,
      ])

    sizing = GridLayout.resize(sizing, input, .rows, divider: 0, by: -150)
    let rows = GridLayout.arrange(input, sizing: sizing)
    #expect(rows.tiles.map(\.frame.height) == [300, 300, 300, 600, 600, 600])
    expectGrid(rows, input)

    // Nonsense dividers and deltas leave sizing alone.
    #expect(GridLayout.resize(sizing, input, .columns, divider: 2, by: 10) == sizing)
    #expect(GridLayout.resize(sizing, input, .rows, divider: -1, by: 10) == sizing)
    #expect(GridLayout.resize(sizing, input, .rows, divider: 0, by: .nan) == sizing)

    // A shape change falls back to even sizes; the old sizing returns with the old shape.
    var more = input
    more.windows = windows(8)
    let changed = GridLayout.arrange(more, sizing: sizing)
    #expect(Set(changed.tiles.prefix(4).map(\.frame.width)).count == 1)
    expectGrid(changed, more)
    #expect(GridLayout.arrange(input, sizing: sizing) == rows)
  }
}
