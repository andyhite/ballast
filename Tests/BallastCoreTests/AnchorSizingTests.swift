import BallastCore
import CoreGraphics
import Testing

@Suite struct AnchorSizingTests {
  @Test func competingAnchorsShareShortageUntilAMinimumBinds() throws {
    let cases: [(CGFloat, [CGFloat])] = [(40, [700, 700]), (760, [760, 640])]
    for (minimum, expected) in cases {
      let parts = try #require(
        LayoutGeometry.anchoredSplit(
          origin: -1700, length: 1410, usableLength: 1600, minimums: [minimum, 40],
          weights: [1, 9], gap: 10, fractions: [0.5, 0.5]))
      #expect(parts.map(\.length) == expected)
      #expect(parts.map(\.requested) == [800, 800])
      #expect(parts.map(\.constraint) == [.shortage, .shortage])
    }
  }

  @Test func unequalTargetsFreezeInOrderOfHeadroomNotLayoutOrder() throws {
    // The flexible span takes its minimum; 300 points come off the four targets.
    let parts = try #require(
      LayoutGeometry.anchoredSplit(
        origin: 0, length: 1800, usableLength: 2000, minimums: [40, 390, 100, 520, 40],
        gap: 0, fractions: [0.4, 0.2, nil, 0.3, 0.1]))
    #expect(parts.map(\.length) == [695, 390, 100, 520, 95])
    #expect(parts.map(\.requested) == [800, 400, nil, 600, 200])
  }

  @Test func nestedSplitUsesDisplayFractionAndWeightsOnlyFlexibleNeighbors() throws {
    for (length, expected) in [(1020, [150, 400, 450]), (620, [100, 400, 100])] {
      let parts = try #require(
        LayoutGeometry.anchoredSplit(
          origin: 72, length: CGFloat(length), usableLength: 1600, minimums: [100, 40, 40],
          weights: [1, 50, 3], gap: 10, fractions: [nil, 0.25, nil]))
      #expect(parts.map(\.length) == expected.map { CGFloat($0) })
      #expect(parts.allSatisfy { $0.constraint == nil })
      #expect(parts[1].requested == 400)
    }
  }

  @Test func minimumOverridesRequestBeforeFlexibleSpaceIsShared() throws {
    let parts = try #require(
      LayoutGeometry.anchoredSplit(
        origin: 0, length: 1000, usableLength: 1000, minimums: [300, 100, 40], gap: 5,
        fractions: [0.2, nil, 0.4]))
    #expect(parts.map(\.length) == [300, 290, 400])
    #expect(parts.map(\.constraint) == [.minimum, nil, nil])
  }

  @Test func unavoidableSurplusIsSharedInPointsAndSingleSpanFills() throws {
    let parts = try #require(
      LayoutGeometry.anchoredSplit(
        origin: 20, length: 909, usableLength: 1000, minimums: [40, 40],
        weights: [8, 2], gap: 8, fractions: [0.2, 0.4]))
    #expect(parts.map(\.length) == [351, 550])
    #expect(parts.map(\.constraint) == [.surplus, .surplus])
    let single = try #require(
      LayoutGeometry.anchoredSplit(
        origin: 20, length: 909, usableLength: 1000, minimums: [40], gap: 8, fractions: [0.2]))
    #expect(single.map(\.length) == [909])
    #expect(single.first?.constraint == .surplus)
  }

  @Test func onlyHardMinimumsAndGapsTriggerOverflow() throws {
    func split(_ length: CGFloat, _ fractions: [CGFloat?]) -> [LayoutGeometry.AnchorSpan]? {
      LayoutGeometry.anchoredSplit(
        origin: 0, length: length, usableLength: 1600,
        minimums: Array(repeating: 300, count: fractions.count), gap: 10, fractions: fractions)
    }
    #expect(split(609, [0.9, 0.9]) == nil)
    #expect(split(609, [nil, nil]) == nil)
    #expect(split(610, [0.9, 0.9])?.map(\.length) == [300, 300])
    #expect(split(250, [0.9])?.map(\.length) == [250])
    #expect(split(0, []) == [])
  }

  @Test func suspendedAndUnanchoredAxesKeepOrdinaryGeometry() throws {
    let minimums: [CGFloat] = [90, 400, 40]
    let weights: [CGFloat] = [2, 1, 4]
    let ordinary = LayoutGeometry.split(
      origin: -900, length: 1003, minimums: minimums, weights: weights, gap: 7)
    for suspended in [true, false] {
      let parts = try #require(
        LayoutGeometry.anchoredSplit(
          origin: -900, length: 1003, usableLength: 1400, minimums: minimums, weights: weights,
          gap: 7, fractions: [nil, suspended ? 0.5 : nil, nil], suspended: suspended))
      #expect(parts.map(\.origin) == ordinary.map(\.origin))
      #expect(parts.map(\.length) == ordinary.map(\.length))
      #expect(parts[1].requested == (suspended ? 700 : nil))
      #expect(parts[1].constraint == (suspended ? .suspended : nil))
    }
  }

  @Test func pressureAndDisplayChangesNeverReplaceTheSavedShare() throws {
    let fractions: [CGFloat?] = [0.5, nil]
    func split(_ display: CGFloat, _ available: CGFloat) throws -> LayoutGeometry.AnchorSpan {
      try #require(
        LayoutGeometry.anchoredSplit(
          origin: 0, length: available, usableLength: display, minimums: [40, 300], gap: 10,
          fractions: fractions)?.first)
    }
    let original = try split(1800, 1800)
    #expect(original.length == 900)
    let constrained = try split(1200, 800)
    #expect(constrained.requested == 600 && constrained.length == 490)
    #expect(constrained.constraint == .shortage)
    let restored = try split(1200, 1200)
    #expect(restored.length == 600 && restored.constraint == nil)
    #expect(try split(1800, 1800) == original)
  }

  @Test func focusChangesDoNotDecideWhoGetsTheOddPoint() throws {
    var model = SpaceModel(names: ["One"])
    let first = WindowID(pid: 10, number: 1)
    let second = WindowID(pid: 20, number: 2)
    model.adopt(first)
    model.adopt(second)
    let shares: [WindowID: CGFloat] = [first: 0.5, second: 0.4]
    for focused in [second, first, second] {
      model.focus(focused)
      #expect(model.focusTarget == focused)
      let order = model.spaces[0].windows
      let parts = try #require(
        LayoutGeometry.anchoredSplit(
          origin: -1600, length: 1401, usableLength: 1600, minimums: [40, 40],
          gap: 0, fractions: order.map { shares[$0] }))
      #expect(parts.map(\.length) == [781, 620])
    }
  }

  @Test func roundingUsesStableSpanOrderWithoutDrift() throws {
    let third: CGFloat = 1 / 3
    func split(_ length: CGFloat) throws -> [LayoutGeometry.AnchorSpan] {
      try #require(
        LayoutGeometry.anchoredSplit(
          origin: -725, length: length, usableLength: 1000, minimums: [40, 40, 40],
          gap: 7, fractions: [third, third, third]))
    }
    let thirds = try split(1014)
    #expect(thirds.map(\.length) == [333, 334, 333])
    #expect(thirds.allSatisfy { $0.requested == third * 1000 && $0.constraint == nil })
    for length in 999...1014 {
      let parts = try split(CGFloat(length))
      #expect(parts.first?.origin == -725)
      #expect(parts.last.map { $0.origin + $0.length } == CGFloat(length - 725))
      for (a, b) in zip(parts, parts.dropFirst()) { #expect(a.origin + a.length + 7 == b.origin) }
      #expect(try split(CGFloat(length)) == parts)
    }
  }
}
