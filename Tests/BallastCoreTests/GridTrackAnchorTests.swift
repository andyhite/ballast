import CoreGraphics
import Testing

@testable import BallastCore

@Suite struct GridTrackAnchorTests {
  private let w = (0..<6).map { WindowID(pid: 71, number: $0) }
  private let area = CGRect(x: -1000, y: 30, width: 1000, height: 800)

  @Test func onlyVisibleSlotsContributeToTrackAndGridRequests() {
    var input = LayoutInput(bounds: area, gap: 10, outerGap: 0, windows: w)
    input.preferences.trackGroupSize = 2
    input.minimums = [
      w[0]: CGSize(width: 400, height: 40), w[1]: CGSize(width: 600, height: 40),
      w[2]: CGSize(width: 40, height: 400), w[3]: CGSize(width: 300, height: 40),
      w[4]: CGSize(width: 40, height: 500),
    ]
    input.anchors = [
      w[0]: .init(width: 0.4, height: 0.6), w[1]: .init(width: 1, height: 1),
      w[2]: .init(width: 0.8, height: nil), w[4]: .init(width: 1, height: 1),
    ]
    let rows = TrackLayout.arrange(input, sizing: .init(orientation: .rows))
    #expect(rows.overflow == [w[1], w[4], w[5]])
    #expect(rows.tiles.map(\.frame.width) == [1000, 690, 300])
    #expect(rows.tiles.map(\.frame.height) == [390, 400, 400])
    #expect(rows.anchorOutcomes[w[0]]?.width?.constraint == .suspended)
    #expect(rows.anchorOutcomes[w[0]]?.height?.requested == 480)
    #expect(rows.anchorOutcomes[w[0]]?.height?.constraint == .shortage)
    #expect(rows.anchorOutcomes[w[2]]?.width?.constraint == .shortage)
    #expect(rows.anchorOutcomes[w[1]] == nil && rows.anchorOutcomes[w[4]] == nil)

    input.preferences.gridColumns = 2
    input.minimums = [w[4]: CGSize(width: 1100, height: 900)]
    input.anchors = [w[0]: .init(width: 0.4, height: 0.6), w[4]: .init(width: 1, height: 1)]
    let grid = GridLayout.arrange(input)
    #expect(grid.overflow == [w[4], w[5]])
    #expect(grid.tiles.first?.frame.size == CGSize(width: 400, height: 480))
    #expect(grid.anchorOutcomes[w[4]] == nil)
  }

  @Test func partialRowSharesOnlyAlignedColumns() {
    var input = LayoutInput(
      bounds: CGRect(x: -1010, y: 0, width: 1020, height: 840), reserved: EdgeInsets(top: 20),
      gap: 10, windows: Array(w.prefix(5)))
    input.preferences.gridColumns = 3
    input.preferences.gridStretchLastRow = false
    input.anchors = [
      w[0]: .init(width: 0.2, height: 0.25), w[1]: .init(width: nil, height: 0.5),
      w[3]: .init(width: 0.4, height: nil),
    ]
    let sizing = GridLayout.Sizing(columns: [1, 2, 3], rows: [1, 2])
    let aligned = GridLayout.arrange(input, sizing: sizing)
    #expect(aligned.workArea == area)
    #expect(
      aligned.tiles.map(\.frame) == [
        CGRect(x: -1000, y: 30, width: 400, height: 400),
        CGRect(x: -590, y: 30, width: 232, height: 400),
        CGRect(x: -348, y: 30, width: 348, height: 400),
        CGRect(x: -1000, y: 440, width: 400, height: 390),
        CGRect(x: -590, y: 440, width: 232, height: 390),
      ])
    #expect(aligned.anchorOutcomes[w[0]]?.width?.requested == 200)
    #expect(aligned.anchorOutcomes[w[0]]?.width?.constraint == .shared)
    #expect(aligned.anchorOutcomes[w[0]]?.height?.constraint == .shared)
    #expect(aligned.anchorOutcomes[w[3]]?.width?.length == 400)

    input.preferences.gridStretchLastRow = true
    let stretched = GridLayout.arrange(input, sizing: sizing)
    expectUsable(stretched, input)
    #expect(stretched.tiles.map(\.frame.width) == [200, 312, 468, 400, 590])
    #expect(stretched.tiles.last?.frame.maxX == area.maxX)
    #expect(stretched.anchorOutcomes[w[0]]?.width?.constraint == nil)

    // The last row cannot align at these minimums, even when alignment is preferred.
    input.preferences.gridStretchLastRow = false
    input.minimums[w[2]] = CGSize(width: 500, height: 40)
    input.minimums[w[3]] = CGSize(width: 550, height: 40)
    let fallback = GridLayout.arrange(input, sizing: sizing)
    #expect(fallback.tiles.map(\.frame.width) == [200, 280, 500, 550, 440])
    #expect(fallback.anchorOutcomes[w[3]]?.width?.constraint == .minimum)
  }

  @Test func sharedGridSpansPayTheShortfallOnce() {
    var input = LayoutInput(bounds: area, gap: 10, outerGap: 0, windows: Array(w.prefix(4)))
    input.preferences.gridColumns = 2
    input.minimums[w[2]] = CGSize(width: 550, height: 40)
    input.anchors = [
      w[0]: .init(width: 0.7, height: 0.75), w[1]: .init(width: 0.7, height: 0.75),
      w[2]: .init(width: 0.6, height: 0.75),
    ]
    let grid = GridLayout.arrange(input)
    expectUsable(grid, input)
    #expect(grid.tiles.map(\.frame.width) == [550, 440, 550, 440])
    #expect(grid.tiles.map(\.frame.height) == [395, 395, 395, 395])
    #expect(grid.anchorOutcomes[w[2]]?.width?.requested == 600)
    #expect(grid.anchorOutcomes[w[2]]?.width?.constraint == .shortage)
    #expect(grid.anchorOutcomes[w[0]]?.height?.length == 395)
    input.windows.removeLast()
    let lone = GridLayout.arrange(input)
    #expect(lone.tiles.last?.frame.width == area.width)
    #expect(lone.anchorOutcomes[w[2]]?.width?.constraint == .suspended)
    #expect(lone.anchorOutcomes[w[2]]?.height?.constraint == .shortage)
  }

  @Test func rotatingManualTracksKeepsRequestsOnTheirPhysicalAxes() {
    var input = LayoutInput(bounds: area, gap: 10, outerGap: 0, windows: Array(w.prefix(3)))
    input.anchors = [w[0]: .init(width: 0.3, height: 0.25), w[1]: .init(width: 0.5, height: nil)]
    var sizing = TrackLayout.group(.init(), input, window: w[1], toward: .previous).sizing
    let columns = TrackLayout.arrange(input, sizing: sizing)
    #expect(
      columns.tiles.map(\.frame) == [
        CGRect(x: -1000, y: 30, width: 500, height: 200),
        CGRect(x: -1000, y: 240, width: 500, height: 590),
        CGRect(x: -490, y: 30, width: 490, height: 800),
      ])
    #expect(columns.anchorOutcomes[w[0]]?.width?.constraint == .shared)
    sizing.orientation = .rows
    let rows = TrackLayout.arrange(input, sizing: sizing)
    #expect(
      rows.tiles.map(\.frame) == [
        CGRect(x: -1000, y: 30, width: 395, height: 200),
        CGRect(x: -595, y: 30, width: 595, height: 200),
        CGRect(x: -1000, y: 240, width: 1000, height: 590),
      ])
    #expect(rows.anchorOutcomes[w[1]]?.width?.requested == 500)
    #expect(rows.anchorOutcomes[w[1]]?.width?.origin == -595)
    #expect(rows.anchorOutcomes[w[1]]?.width?.constraint == .surplus)
    #expect(rows.anchorOutcomes[w[0]]?.height?.length == 200)
    sizing.orientation = .columns
    #expect(TrackLayout.arrange(input, sizing: sizing) == columns)
  }

  @Test func trackEditsRetainFlexibleRatiosAndMemberShares() {
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1200, height: 900), windows: Array(w.prefix(5)))
    var sizing = TrackLayout.group(.init(), input, window: w[1], toward: .previous).sizing
    sizing = TrackLayout.group(sizing, input, window: w[2], toward: .previous).sizing
    sizing = TrackLayout.resize(sizing, input, window: w[3], axis: .columns, by: 100)
    sizing = TrackLayout.resize(sizing, input, window: w[1], axis: .rows, by: 100)
    let original = TrackLayout.arrange(input, sizing: sizing)
    input.anchors[w[0]] = .init(width: 0.5, height: 0.5)
    let anchored = TrackLayout.arrange(input, sizing: sizing)
    #expect(anchored.tiles.map(\.frame.width) == [600, 600, 600, 375, 225])
    #expect(anchored.tiles.map(\.frame.height) == [450, 300, 150, 900, 900])

    input.windows.insert(w[5], at: 1)
    input.anchors[w[5]] = .init(width: 0.6, height: 0.25)
    sizing = sizing.matched(to: input.windows)
    #expect(sizing.groups(input.windows) == [[w[0], w[5], w[1], w[2]], [w[3]], [w[4]]])
    let inserted = TrackLayout.arrange(input, sizing: sizing)
    #expect(inserted.tiles.map(\.frame.width) == [720, 720, 720, 720, 300, 180])
    #expect(inserted.tiles.map(\.frame.height) == [450, 225, 150, 75, 900, 900])
    input.windows.remove(at: 1)
    sizing = sizing.matched(to: input.windows)
    #expect(TrackLayout.arrange(input, sizing: sizing) == anchored)
    input.anchors.removeAll()
    #expect(TrackLayout.arrange(input, sizing: sizing) == original)

    input.anchors[w[2]] = .init(width: 0.25, height: 0.3)
    let split = TrackLayout.split(sizing, input, window: w[2])
    #expect(split.position == nil)
    #expect(split.sizing.groups(input.windows) == [[w[0], w[1]], [w[2]], [w[3]], [w[4]]])
    let solo = TrackLayout.arrange(input, sizing: split.sizing)
    #expect(solo.tiles[2].frame.size == CGSize(width: 300, height: 900))
    #expect(solo.anchorOutcomes[w[2]]?.height?.constraint == .suspended)
    let joined = TrackLayout.group(split.sizing, input, window: w[2], toward: .previous)
    let back = TrackLayout.arrange(input, sizing: joined.sizing)
    #expect(back.tiles[2].frame.size == CGSize(width: 300, height: 270))
    #expect(back.anchorOutcomes[w[2]]?.height?.constraint == nil)
  }

  @Test(arguments: [LayoutName.grid, .track])
  func stackSelectionAndFocusKeepOneSlotAndIndividualOutcomes(_ layout: LayoutName) {
    var model = SpaceModel(names: ["Work"])
    for window in w.prefix(5) { model.adopt(window) }
    model.group(w[1], with: w[0])
    var input = LayoutInput(bounds: area, windows: model.spaces[0].windows)
    input.preferences.gridColumns = 2
    input.preferences.trackGroupSize = 2
    input.anchors = [w[0]: .init(width: 0.6, height: 0.25), w[1]: .init(width: 0.4, height: 0.5)]
    var state = SpaceLayoutState(layout: layout)
    for active in [w[0], w[1]] {
      model.selectInGroup(active)
      let space = model.spaces[0]
      let result = state.arrange(input, in: space, focus: active)
      #expect(result.tiles.map(\.window) == [active, w[2], w[3], w[4]])
      #expect(result.tiles.first?.frame == CGRect(x: -1000, y: 30, width: 600, height: 400))
      #expect(result.anchorOutcomes[w[0]]?.height?.requested == 200)
      #expect(result.anchorOutcomes[w[0]]?.height?.constraint == .shared)
      #expect(result.anchorOutcomes[w[1]]?.width?.requested == 400)
      #expect(result.anchorOutcomes[w[1]]?.width?.length == 600)
      #expect(state.arrange(input, in: space, focus: w[4]) == result)
      input.minimums[w[1]] = CGSize(width: 650, height: 40)
      input.minimums[w[0]] = CGSize(width: 40, height: 460)
      let constrained = state.arrange(input, in: space, focus: active)
      #expect(constrained.tiles.first?.frame.size == CGSize(width: 650, height: 460))
      #expect(constrained.anchorOutcomes[w[0]]?.width?.constraint == .minimum)
      #expect(constrained.anchorOutcomes[w[1]]?.height?.constraint == .minimum)
      input.minimums.removeAll()
    }
  }

  @Test(arguments: [LayoutName.grid, .track])
  func committedRequestsRecoverAfterRedocking(_ layout: LayoutName) throws {
    let fixture = SpaceTransitionTests()
    var (session, _) = try fixture.start()
    let space = try #require(session.model.space(fixture.one))
    let first = space.windows[0]
    let fraction: CGFloat = 901 / 1800
    session.anchors[first] = .init(width: fraction, height: 0.5)
    var input = LayoutInput(
      bounds: area, gap: 10, outerGap: 0, windows: space.windows,
      minimums: [space.windows[1]: CGSize(width: 700, height: 40)])
    input.preferences.gridColumns = 2
    input.anchors = session.anchors
    var state = SpaceLayoutState(layout: layout)
    for (width, actual) in [(1800, 901), (1200, 490), (1800, 901)] {
      input.bounds.size.width = CGFloat(width)
      let pass = LayoutPass(space: space, screen: 1, layout: layout, state: state, input: input)
      session.commit(pass)
      state = pass.state
      let outcome = try #require(session.anchorOutcome(for: first))
      #expect(outcome.width?.length == CGFloat(actual))
      #expect(outcome.width?.requested == fraction * CGFloat(width))
      #expect(outcome.width?.constraint == (width == 1200 ? .shortage : nil))
      #expect(outcome.height?.constraint == .suspended)
      #expect(session.anchors == input.anchors)
      #expect(pass.placed.map(\.window) == space.windows)
    }
  }
}
