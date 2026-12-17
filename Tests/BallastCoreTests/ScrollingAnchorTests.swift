import CoreGraphics
import Testing

@testable import BallastCore

@Suite struct ScrollingAnchorTests {
  private let w = (0..<6).map { WindowID(pid: 80, number: $0) }
  private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)

  @Test func mixedColumnsKeepOrdinaryAndResizedWidthsAndSkipOverflowOutcomes() throws {
    // Insets and the outer gap shrink the denominator: shares are of the usable area.
    var input = LayoutInput(
      bounds: CGRect(x: 100, y: 50, width: 1480, height: 900), reserved: EdgeInsets(left: 40),
      gap: 8, outerGap: 10, windows: Array(w.prefix(5)))
    let sizing = ScrollingLayout.resize(ScrollingLayout.Sizing(), input, window: w[1], by: -100)
    let plain = ScrollingLayout.arrange(input, sizing: sizing, focus: w[2])
    input.anchors = [
      w[0]: .init(width: 0.25, height: nil), w[2]: .init(width: 0.6, height: nil),
      w[3]: .init(width: nil, height: 0.5), w[4]: .init(width: 0.3, height: 0.3),
    ]
    let result = ScrollingLayout.arrange(input, sizing: sizing, focus: w[2])
    expectUsable(result, input, strips: true)
    let area = result.workArea
    #expect(area.width == 1420)
    #expect(result.tiles.map(\.window) == [w[1], w[2], w[3]])
    #expect(result.tiles.map(\.frame.width) == [606, 852, 706])
    #expect(plain.tiles.map(\.frame.width) == [606, 706, 706])
    #expect(result.tiles.allSatisfy { $0.frame.height == area.height })
    // Hidden columns report nothing, even with a request.
    #expect(result.overflow == [w[0], w[4]])
    #expect(result.anchorOutcomes[w[0]] == nil && result.anchorOutcomes[w[4]] == nil)
    let own = try #require(result.anchorOutcomes[w[2]]?.width)
    #expect(own.requested == 852 && own.length == 852 && own.constraint == nil)
    #expect(own.origin == result.tiles[1].frame.minX)
    #expect(result.anchorOutcomes[w[2]]?.height == nil)
    // A dormant height still reports its request against the whole column.
    let dormant = try #require(result.anchorOutcomes[w[3]]?.height)
    #expect(dormant.constraint == .suspended)
    #expect(dormant.requested == 0.5 * area.height && dormant.length == area.height)
    #expect(result.anchorOutcomes[w[3]]?.width == nil)
    #expect(result.anchorOutcomes[w[1]] == nil)
  }

  @Test(arguments: [CGFloat(0), 8, 20])
  func innerGapSeparatesColumnsWithoutChangingAnchoredWidth(_ gap: CGFloat) {
    var input = LayoutInput(bounds: laptop, gap: gap, outerGap: 0, windows: Array(w.prefix(3)))
    input.anchors = [w[1]: .init(width: 0.4, height: nil)]
    let result = ScrollingLayout.arrange(input, focus: w[1])
    expectUsable(result, input, strips: true)
    let tiles = result.tiles.map(\.frame)
    #expect(tiles.count == 3 && tiles[1].width == 576)
    #expect(tiles[0].maxX + gap == tiles[1].minX && tiles[1].maxX + gap == tiles[2].minX)
    #expect(tiles[0].width == tiles[2].width)
  }

  @Test(arguments: [false, true], [false, true])
  func peeksStackOnlyAtSharedDisplayEdges(left: Bool, right: Bool) {
    var input = LayoutInput(bounds: laptop, windows: Array(w.prefix(3)))
    (input.displayLeft, input.displayRight) = (left, right)
    input.anchors = [
      w[0]: .init(width: 0.625, height: nil), w[1]: .init(width: 0.4, height: nil),
    ]
    let result = ScrollingLayout.arrange(input, focus: w[1])
    expectUsable(result, input, strips: true)
    // At two shared edges the 900 and 720 pt neighbours cannot both fit behind focus.
    let conflict = left && right
    #expect(result.tiles.map(\.frame.width) == (conflict ? [900, 576] : [900, 576, 720]))
    let xs = result.tiles.map(\.frame.minX)
    #expect(xs == (conflict ? [0, 432] : [left ? 0 : -468, 432, right ? 720 : 1008]))
    #expect(result.anchorOutcomes[w[0]]?.width?.length == 900)
    #expect(result.anchorOutcomes[w[0]]?.width?.origin == xs.first)
    #expect(result.raised == (left || right ? w[1] : nil))
    #expect(result.overflow == (conflict ? [w[2]] : []))
  }

  @Test func focusRevealsAnOffscreenColumnWithoutChangingItsWidth() {
    var input = LayoutInput(bounds: laptop, gap: 8, outerGap: 10, windows: Array(w.prefix(4)))
    input.anchors = [w[1]: .init(width: 1, height: nil), w[3]: .init(width: 0.3, height: nil)]
    let result = ScrollingLayout.arrange(input, focus: w[1])
    expectUsable(result, input, strips: true)
    #expect(result.tiles == [WindowFrame(w[1], result.workArea)])
    #expect(result.overflow == [w[0], w[2], w[3]])
    #expect(result.anchorOutcomes[w[1]]?.width?.length == result.workArea.width)
    #expect(result.anchorOutcomes[w[3]] == nil)
    // An anchored focus further along is still shown whole.
    let last = ScrollingLayout.arrange(input, focus: w[3])
    expectUsable(last, input, strips: true)
    #expect(last.tiles.last?.window == w[3])
    #expect(last.tiles.last?.frame.width == 0.3 * last.workArea.width)
    #expect(last.workArea.contains(last.tiles.last?.frame ?? .null))
  }

  @Test func workAreaCapsEvenAnOversizedMinimum() throws {
    var input = LayoutInput(
      bounds: laptop, windows: [w[1]],
      minimums: [w[1]: CGSize(width: 1800, height: 0)])
    input.anchors = [w[1]: .init(width: 0.3, height: nil)]
    let result = ScrollingLayout.arrange(input, focus: w[1])
    let outcome = try #require(result.anchorOutcomes[w[1]]?.width)
    #expect(result.tiles == [WindowFrame(w[1], laptop)])
    #expect(outcome.requested == 432 && outcome.length == 1440 && outcome.constraint == .minimum)
  }

  @Test func groupKeepsItsWidestRequestAcrossSelectionAndClamping() throws {
    var model = SpaceModel(names: ["Work"])
    for window in w.prefix(4) { model.adopt(window) }
    model.group(w[3], with: w[2])
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), windows: model.spaces[0].windows)
    input.anchors = [
      w[2]: .init(width: 0.62, height: 0.25), w[3]: .init(width: 0.4, height: nil),
    ]
    var state = SpaceLayoutState(layout: .scrolling)
    for active in [w[2], w[3]] {
      model.selectInGroup(active)
      let result = state.arrange(input, in: model.spaces[0], focus: active)
      // The selected member is shown; the group's column takes the largest request.
      #expect(result.tiles.map(\.window) == [w[1], active])
      #expect(result.overflow == [w[0]])
      #expect(result.tiles.last?.frame.width == 620)
      let first = try #require(result.anchorOutcomes[w[2]])
      let second = try #require(result.anchorOutcomes[w[3]])
      #expect(first.width?.requested == 620 && first.width?.constraint == nil)
      #expect(second.width?.requested == 400 && second.width?.length == 620)
      #expect(second.width?.constraint == .shared)
      #expect(first.height?.constraint == .suspended && second.height == nil)

      input.minimums[w[3]] = CGSize(width: 670, height: 0)
      let clamped = state.arrange(input, in: model.spaces[0], focus: active)
      #expect(clamped.tiles.last?.frame.width == 670)
      #expect(clamped.anchorOutcomes[w[2]]?.width?.constraint == .minimum)
      input.minimums.removeAll()
      #expect(state.arrange(input, in: model.spaces[0], focus: active) == result)
    }
  }
}
