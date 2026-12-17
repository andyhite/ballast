import BallastCore
import CoreGraphics
import Testing

private let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)

private func ids(_ n: Int) -> [WindowID] { (0..<n).map { WindowID(pid: 900, number: $0) } }

private func input(
  _ windows: [WindowID], floating: Set<WindowID> = [], frames: [WindowID: CGRect] = [:],
  _ edit: (inout LayoutPreferences) -> Void = { _ in }
) -> LayoutInput {
  var prefs = LayoutPreferences()
  edit(&prefs)
  return LayoutInput(
    bounds: screen, reserved: EdgeInsets(top: 30), gap: 10, outerGap: 20, windows: windows,
    floating: floating, frames: frames, preferences: prefs)
}

@Suite struct LayoutPreferencesEngineTests {
  @Test func stackWidthSetsPrimaryShare() {
    let w = ids(3)
    let narrow = StackLayout.arrange(input(w) { $0.stackWidth = 30 })
    let wide = StackLayout.arrange(input(w) { $0.stackWidth = 70 })
    #expect(narrow.tiles[0].frame.width < narrow.tiles[1].frame.width)
    #expect(wide.tiles[0].frame.width > wide.tiles[1].frame.width)
  }

  @Test func rightPrimaryKeepsOrderAndGrowsToTheLeft() {
    let w = ids(3)
    var base = input(w) { $0.stackPrimaryRight = true }
    var state = SpaceLayoutState(layout: .stack)
    let before = state.arrange(base, focus: nil)
    #expect(before.tiles.map(\.window) == w)
    #expect(before.tiles[0].frame.maxX == before.workArea.maxX)
    #expect(before.tiles[1].frame.minX == before.workArea.minX)
    state.resize(w[0], axis: .columns, by: 70, in: &base)
    let after = state.arrange(base, focus: nil)
    #expect(after.tiles[0].frame.minX == before.tiles[0].frame.minX - 70)
    #expect(after.tiles[1].frame.maxX + base.gap == after.tiles[0].frame.minX)
  }

  @Test func floatingKeepInsideMovesWholeWindowIn() {
    let w = ids(1)
    let hanging = [w[0]: CGRect(x: 900, y: 500, width: 600, height: 500)]
    let loose = FloatingLayout.arrange(input(w, frames: hanging))
    #expect(loose.floats[0].frame == hanging[w[0]])
    let kept = FloatingLayout.arrange(input(w, frames: hanging) { $0.floatingKeepInside = true })
    #expect(kept.workArea.contains(kept.floats[0].frame))
    let inside = [w[0]: CGRect(x: 100, y: 100, width: 300, height: 300)]
    #expect(
      FloatingLayout.arrange(input(w, frames: inside) { $0.floatingKeepInside = true })
        .floats[0].frame == inside[w[0]])
  }

  @Test func floatingCentersOnlyWindowsThatNeedRecovery() {
    let w = ids(2)
    let frames = [
      w[0]: CGRect(x: 1300, y: 80, width: 400, height: 300),
      w[1]: CGRect(x: 900, y: 100, width: 400, height: 300),
    ]
    var base = input(w, frames: frames) { $0.floatingCenterOnRecovery = true }
    let result = FloatingLayout.arrange(base)
    #expect(result.floats[0].frame == CGRect(x: 400, y: 265, width: 400, height: 300))
    #expect(result.floats[1].frame == frames[w[1]])
    base.preferences.floatingKeepInside = true
    #expect(FloatingLayout.arrange(base).floats[1].frame == result.floats[0].frame)
  }

  @Test func monocleCanIgnoreOuterGapButKeepsBars() {
    let w = ids(2)
    let gapped = MonocleLayout.arrange(input(w), focus: w[0]).tiles[0].frame
    let flush = MonocleLayout.arrange(input(w) { $0.monocleUseGaps = false }, focus: w[0])
      .tiles[0].frame
    #expect(gapped == CGRect(x: 20, y: 50, width: 1160, height: 730))
    #expect(flush == CGRect(x: 0, y: 30, width: 1200, height: 770))
  }

  @Test func monocleCentersWithinGapsAndRespectsFocusedMinimums() {
    let w = ids(2)
    var base = input(w) {
      $0.monocleWidth = 50
      $0.monocleHeight = 80
    }
    base.minimums[w[1]] = CGSize(width: 900, height: 1000)
    let state = SpaceLayoutState(layout: .monocle)
    let small = state.arrange(base, focus: w[0])
    #expect(small.tiles[0].frame == CGRect(x: 310, y: 123, width: 580, height: 584))
    let large = state.arrange(base, focus: w[1])
    #expect(large.tiles[0].frame == CGRect(x: 150, y: 50, width: 900, height: 730))
    #expect(large.raised == w[1] && large.overflow == [w[0]])
  }

  @Test func bspFirstSplitForcesAxis() {
    let w = ids(2)
    let cols = BSPLayout.arrange(input(w) { $0.bspFirstSplit = .columns }).tiles
    let rows = BSPLayout.arrange(input(w) { $0.bspFirstSplit = .rows }).tiles
    #expect(cols[0].frame.minY == cols[1].frame.minY)
    #expect(rows[0].frame.minX == rows[1].frame.minX)
    // A landscape display splits into columns on its own.
    #expect(BSPLayout.arrange(input(w)).tiles[0].frame.minY == cols[1].frame.minY)
  }

  @Test func gridColumnsPrefersCountWithoutLosingTiles() {
    let w = ids(6)
    let auto = GridLayout.shape(input(w))
    #expect(GridLayout.shape(input(w) { $0.gridColumns = 2 }).columns == 2)
    #expect(GridLayout.shape(input(w) { $0.gridColumns = 8 }).columns == 6)
    #expect(GridLayout.shape(input(w) { $0.gridColumns = 2 }).count == auto.count)
    let tight = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 300, height: 800), windows: w,
      minimums: Dictionary(uniqueKeysWithValues: w.map { ($0, CGSize(width: 140, height: 40)) }),
      preferences: input(w) { $0.gridColumns = 5 }.preferences)
    #expect(GridLayout.shape(tight).columns <= 2, "fit beats preference")
    #expect(GridLayout.shape(tight).count == 6)
  }

  @Test func gridAlignsPartialRowsUnlessMinimumsWouldCostATile() {
    let w = ids(5)
    var base = input(w) {
      $0.gridColumns = 3
      $0.gridStretchLastRow = false
    }
    base.minimums[w[3]] = CGSize(width: 500, height: 100)
    let aligned = GridLayout.arrange(base).tiles
    #expect(aligned[0].frame.width == 500)
    #expect(aligned[4].frame.minX == aligned[1].frame.minX)
    #expect(aligned[4].frame.maxX == aligned[1].frame.maxX)
    base.minimums[w[2]] = CGSize(width: 700, height: 100)
    let stretched = GridLayout.arrange(base)
    #expect(stretched.tiles.map(\.window) == w)
    #expect(stretched.tiles[4].frame.maxX == stretched.workArea.maxX)
    #expect(stretched.tiles[3].frame.width >= 500)
  }

  @Test func trackRowsFlipsOrientationOnlyWhenChanged() {
    let w = ids(3)
    var state = SpaceLayoutState(layout: .track)
    let base = input(w)
    let grouped = TrackLayout.group(state.trackSizing, base, window: w[1], toward: .previous)
    state.setTrackSizing(grouped.sizing)
    var rows = LayoutPreferences()
    rows.trackRows = true
    state.applyPreferences(rows, replacing: LayoutPreferences())
    #expect(state.trackSizing.orientation == .rows)
    #expect(state.trackSizing.groups(w) == [[w[0], w[1]], [w[2]]], "groups survive")
    let tiles = state.arrange(input(w) { $0.trackRows = true }, focus: nil).tiles
    #expect(tiles[0].frame.minX == tiles[2].frame.minX, "rows stack vertically")
    state.applyPreferences(rows, replacing: rows)
    #expect(state.trackSizing.orientation == .rows)
  }

  @Test func scrollingWidthDefaultsUnresizedColumnsOnly() {
    let w = ids(3)
    let base = input(w) { $0.scrollingWidth = 40 }
    let sizing = ScrollingLayout.resize(ScrollingLayout.Sizing(), base, window: w[0], by: 100)
    // A column's own width is read where it is focused: whole, whatever the strips get.
    func width(_ i: Int, _ input: LayoutInput) -> CGFloat {
      let tiles = ScrollingLayout.arrange(input, sizing: sizing, focus: w[i]).tiles
      return tiles.first { $0.window == w[i] }!.frame.width
    }
    let wider = input(w) { $0.scrollingWidth = 50 }
    #expect(width(0, base) > width(1, base))
    #expect(width(0, wider) == width(0, base), "manual width kept")
    #expect(width(1, wider) > width(1, base), "default follows preference")
  }

  @Test func applyingPreferencesKeepsUnrelatedSessionState() {
    let w = ids(4)
    var state = SpaceLayoutState(layout: .stack, primaryRatio: 0.35)
    state.setTrackSizing(
      TrackLayout.group(state.trackSizing, input(w), window: w[1], toward: .previous).sizing)
    var live = input(w)
    state.select(.bsp)
    state.resize(w[0], axis: .columns, by: -100, in: &live)
    state.select(.stack)
    let before = state
    var p = LayoutPreferences()
    p.gridColumns = 3
    p.monocleUseGaps = false
    state.applyPreferences(p, replacing: LayoutPreferences())
    #expect(state == before)
    p.stackWidth = 65
    state.applyPreferences(p, replacing: LayoutPreferences())
    #expect(state.primaryRatio == 0.65)
    #expect(state.bspSizing == before.bspSizing)
    #expect(state.trackSizing == before.trackSizing)
  }
}
