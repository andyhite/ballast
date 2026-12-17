import CoreGraphics
import Testing

@testable import BallastCore

@Suite struct StackBSPAnchorTests {
  private let w = (0..<6).map { WindowID(pid: 70, number: $0) }
  private let area = CGRect(x: -1000, y: 30, width: 1000, height: 800)

  @Test(arguments: [false, true])
  func stackMirrorsTheColumnsButNotTheOrder(_ right: Bool) {
    var input = LayoutInput(
      bounds: CGRect(x: -1010, y: 0, width: 1020, height: 840), reserved: EdgeInsets(top: 20),
      gap: 8, outerGap: 10, windows: Array(w.prefix(4)))
    input.preferences.stackPrimaryRight = right
    input.anchors = [
      w[0]: .init(width: nil, height: 0.6), w[1]: .init(width: 0.3, height: 0.25),
      w[2]: .init(width: 0.4, height: nil), w[3]: .init(width: nil, height: 0.5),
    ]
    let result = StackLayout.arrange(input, primaryRatio: 0.7)
    expectUsable(result, input)
    #expect(result.workArea == area)
    let x: CGFloat = right ? -1000 : -400
    #expect(
      result.tiles.map(\.frame) == [
        CGRect(x: right ? -592 : -1000, y: 30, width: 592, height: 800),
        CGRect(x: x, y: 30, width: 400, height: 200),
        CGRect(x: x, y: 238, width: 400, height: 184),
        CGRect(x: x, y: 430, width: 400, height: 400),
      ])
    let outcomes = result.anchorOutcomes
    #expect(outcomes[w[0]]?.height?.constraint == .suspended)
    #expect(outcomes[w[0]]?.height?.requested == 480)
    #expect(outcomes[w[0]]?.height?.length == 800)
    #expect(outcomes[w[1]]?.width?.requested == 300)
    #expect(outcomes[w[1]]?.width?.origin == x)
    #expect(outcomes[w[1]]?.width?.constraint == .shared)
    #expect(outcomes[w[2]]?.width?.length == 400)
    #expect(outcomes[w[2]]?.width?.constraint == nil)
  }

  @Test func stackSharesPressureOnlyBetweenFittingSpans() {
    var input = LayoutInput(
      bounds: area, windows: Array(w.prefix(5)),
      minimums: [w[1]: CGSize(width: 80, height: 410), w[2]: CGSize(width: 990, height: 50)])
    input.anchors = [
      w[0]: .init(width: 0.7, height: nil), w[1]: .init(width: 0.5, height: 0.75),
      w[2]: .init(width: 1, height: 1), w[3]: .init(width: nil, height: 0.75),
    ]
    let result = StackLayout.arrange(input)
    expectUsable(result, input)
    #expect(result.overflow == [w[2]])
    #expect(result.tiles.map(\.frame.width) == [600, 400, 400, 400])
    #expect(result.tiles.map(\.frame.height) == [800, 410, 350, 40])
    #expect(result.anchorOutcomes[w[0]]?.width?.constraint == .shortage)
    #expect(result.anchorOutcomes[w[1]]?.height?.requested == 600)
    #expect(result.anchorOutcomes[w[1]]?.height?.constraint == .shortage)
    #expect(result.anchorOutcomes[w[2]] == nil)
  }

  @Test(arguments: [LayoutName.stack, .bsp])
  func missingDividersSuspendOnlyTheirAxes(_ layout: LayoutName) {
    let state = SpaceLayoutState(layout: layout)
    var input = LayoutInput(bounds: area, windows: [w[0]])
    input.anchors = [w[0]: .init(width: 0.42, height: 0.7)]
    let alone = state.arrange(input, focus: nil)
    #expect(alone.tiles == [WindowFrame(w[0], area)])
    #expect(alone.anchorOutcomes[w[0]]?.width?.constraint == .suspended)
    #expect(alone.anchorOutcomes[w[0]]?.height?.constraint == .suspended)
    input.windows.append(w[1])
    let pair = state.arrange(input, focus: w[1])
    #expect(pair.tiles.map(\.frame.width) == [420, 580])
    #expect(pair.anchorOutcomes[w[0]]?.width?.constraint == nil)
    #expect(pair.anchorOutcomes[w[0]]?.height?.constraint == .suspended)
  }

  @Test func nestedBSPUsesWholeAreaOnlyAtTheBoundingDivider() {
    var input = LayoutInput(bounds: area, gap: 10, outerGap: 0, windows: Array(w.prefix(5)))
    let sizing = BSPLayout.Sizing(ratios: [0.4, 0.3, 0.8, 0.2])
    let original = BSPLayout.arrange(input, sizing: sizing)
    #expect(original.tiles.map(\.frame.width) == [396, 594, 467, 117, 117])
    #expect(original.tiles.map(\.frame.height) == [800, 237, 553, 109, 434])
    input.anchors = [
      w[2]: .init(width: 0.2, height: 0.6), w[3]: .init(width: nil, height: 0.25),
    ]
    let single = BSPLayout.arrange(input, sizing: sizing)
    expectUsable(single, input)
    #expect(single.tiles.map(\.frame.width) == [396, 594, 200, 384, 384])
    #expect(single.tiles.map(\.frame.height) == [800, 310, 480, 200, 270])
    #expect(single.tiles.last?.frame.maxX == area.maxX)
    #expect(single.tiles.last?.frame.maxY == area.maxY)
    input.anchors[w[3]] = .init(width: 0.25, height: 0.25)
    input.anchors[w[4]] = .init(width: 0.5, height: 0.5)
    let competing = BSPLayout.arrange(input, sizing: sizing)
    expectUsable(competing, input)
    #expect(competing.tiles.map(\.frame.width) == [396, 594, 142, 442, 442])
    #expect(competing.tiles.map(\.frame.height) == [800, 310, 480, 135, 335])
    #expect(competing.anchorOutcomes[w[3]]?.width?.constraint == .shared)
    #expect(competing.anchorOutcomes[w[4]]?.width?.requested == 500)
    #expect(competing.anchorOutcomes[w[4]]?.width?.constraint == .shortage)
    #expect(competing.anchorOutcomes[w[4]]?.height?.length == 335)
  }

  @Test func deeperBSPAnchorGivesWayBeforeTheRootAnchor() throws {
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), gap: 8, windows: Array(w.prefix(4)))
    input.anchors = [
      w[0]: .init(width: 0.6, height: nil), w[2]: .init(width: 0.5, height: nil),
    ]
    let result = BSPLayout.arrange(input)
    expectUsable(result, input)
    #expect(result.tiles.map(\.frame.width) == [854, 562, 514, 40])
    let root = try #require(result.anchorOutcomes[w[0]]?.width)
    #expect(root.requested == 1424 * 0.6 && root.length == 854 && root.constraint == nil)
    let deeper = try #require(result.anchorOutcomes[w[2]]?.width)
    #expect(deeper.requested == 712 && deeper.length == 514 && deeper.constraint == .shortage)
  }

  @Test func rowsFirstBSPRespectsSubtreeMinimumsBeforeNestedRequests() {
    var input = LayoutInput(
      bounds: area, gap: 10, outerGap: 0, windows: Array(w.prefix(4)),
      minimums: [w[2]: CGSize(width: 320, height: 240), w[3]: CGSize(width: 260, height: 180)])
    input.preferences.bspFirstSplit = .rows
    input.anchors = [
      w[0]: .init(width: 0.5, height: 0.8), w[1]: .init(width: 0.55, height: nil),
      w[2]: .init(width: 0.25, height: 0.2),
    ]
    let result = BSPLayout.arrange(input)
    expectUsable(result, input)
    #expect(result.overflow.isEmpty)
    #expect(result.tiles.map(\.frame.height) == [360, 430, 240, 180])
    #expect(result.tiles.map(\.frame.width) == [1000, 610, 380, 380])
    #expect(result.anchorOutcomes[w[0]]?.width?.constraint == .suspended)
    #expect(result.anchorOutcomes[w[0]]?.height?.constraint == .shortage)
    #expect(result.anchorOutcomes[w[2]]?.height?.constraint == .minimum)
    input.bounds.size.height = 479
    let overflow = BSPLayout.arrange(input)
    #expect(overflow.overflow == [w[3]])
    input.anchors.removeAll()
    #expect(BSPLayout.arrange(input).overflow == overflow.overflow)
  }

  @Test(arguments: [LayoutName.stack, .bsp])
  func groupSelectionUsesIndependentMaximaAndReportsIndividualRequests(_ layout: LayoutName) {
    var model = SpaceModel(names: ["Work"])
    for window in w.prefix(4) { model.adopt(window) }
    model.group(w[3], with: w[2])
    var input = LayoutInput(bounds: area, windows: model.spaces[0].windows)
    input.anchors = [
      w[2]: .init(width: 0.62, height: 0.25), w[3]: .init(width: 0.4, height: 0.45),
    ]
    var state = SpaceLayoutState(layout: layout)
    for active in [w[2], w[3]] {
      model.selectInGroup(active)
      let result = state.arrange(input, in: model.spaces[0], focus: active)
      #expect(result.tiles.map(\.window) == [w[0], w[1], active])
      #expect(result.tiles.last?.frame == CGRect(x: -620, y: 470, width: 620, height: 360))
      #expect(result.anchorOutcomes[w[2]]?.height?.requested == 200)
      #expect(result.anchorOutcomes[w[2]]?.height?.constraint == .shared)
      #expect(result.anchorOutcomes[w[3]]?.width?.requested == 400)
      #expect(result.anchorOutcomes[w[3]]?.width?.length == 620)
      input.minimums[w[3]] = CGSize(width: 670, height: 400)
      let constrained = state.arrange(input, in: model.spaces[0], focus: active)
      #expect(constrained.tiles.last?.frame.size == CGSize(width: 670, height: 400))
      #expect(constrained.anchorOutcomes[w[2]]?.width?.constraint == .minimum)
      input.minimums.removeAll()
    }
  }

  @Test(arguments: [LayoutName.stack, .bsp])
  func committedOutcomesRecoverWithoutChangingRatiosOrShares(_ layout: LayoutName) throws {
    let fixture = SpaceTransitionTests()
    var (session, _) = try fixture.start()
    let space = try #require(session.model.space(fixture.one))
    let first = space.windows[0]
    var state = SpaceLayoutState(layout: .bsp, primaryRatio: 0.63)
    var live = LayoutInput(bounds: area, windows: space.windows)
    state.resize(first, axis: .columns, by: -120, in: &live)
    state.select(layout)
    #expect(state.bspSizing.ratios == [0.38])
    var input = LayoutInput(
      bounds: area, windows: space.windows,
      minimums: [space.windows[1]: CGSize(width: 700, height: 40)])
    let fraction: CGFloat = 901 / 1800
    session.anchors[first] = .init(width: fraction, height: nil)
    input.anchors = session.anchors
    let saved = input.anchors
    for (width, actual) in [(1800, 901), (1200, 500), (1800, 901)] {
      input.bounds.size.width = CGFloat(width)
      let pass = LayoutPass(
        space: space, screen: 1, role: .builtIn, layout: layout, state: state, input: input)
      session.commit(pass)
      let outcome = try #require(session.anchorOutcome(for: first)?.width)
      #expect(outcome.length == CGFloat(actual))
      #expect(outcome.requested == fraction * CGFloat(width))
      #expect(outcome.constraint == (width == 1200 ? .shortage : nil))
      #expect(session.anchors == saved)
      state = pass.state
      state.select(.grid)
      _ = state.arrange(input, focus: first)
      state.select(layout)
      #expect(state.arrange(input, focus: nil).tiles == pass.placed)
    }
    #expect(state.primaryRatio == 0.63)
    #expect(state.bspSizing.ratios == [0.38])
    input.anchors.removeAll()
    let ordinary = state.arrange(input, focus: nil)
    #expect(ordinary.tiles.first?.frame.width == (layout == .stack ? 1100 : 684))
    #expect(ordinary.anchorOutcomes.isEmpty)
  }
}
