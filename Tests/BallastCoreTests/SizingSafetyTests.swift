import BallastCore
import CoreGraphics
import Testing

@Suite struct SizingSafetyTests {
  @Test func anchoredSplitRefusesInvalidInputInsteadOfTrapping() {
    #expect(
      LayoutGeometry.anchoredSplit(
        origin: 0, length: 100, usableLength: 100, minimums: [10, 10], gap: 0, fractions: [0.5])
        == nil)
    #expect(
      LayoutGeometry.anchoredSplit(
        origin: 0, length: 100, usableLength: 100, minimums: [10, 10], weights: [1],
        gap: 0, fractions: [0.5, nil]) == nil)
    #expect(
      LayoutGeometry.anchoredSplit(
        origin: 0, length: 100, usableLength: 100, minimums: [.nan, 10], gap: 0,
        fractions: [0.5, nil]) == nil)
  }

  @Test func normalSizingIsUnchanged() throws {
    let parts = try #require(
      LayoutGeometry.anchoredSplit(
        origin: 0, length: 110, usableLength: 110, minimums: [10, 10], gap: 10,
        fractions: [0.5, nil]))
    #expect(parts.map(\.length) == [55, 45])
  }

  @Test func extremeNestedBSPMinimumsStayFinite() {
    let ids = (0..<6).map { WindowID(pid: 1, number: $0) }
    let huge = Dictionary(
      uniqueKeysWithValues: ids.map { ($0, CGSize(width: 1e18, height: 1e18)) })
    let nan = Dictionary(
      uniqueKeysWithValues: ids.map { ($0, CGSize(width: CGFloat.nan, height: .infinity)) })
    for (width, minimums) in [(1440.0, huge), (1440.0, nan), (1e18, [:])] {
      let input = LayoutInput(
        bounds: CGRect(x: 0, y: 0, width: width, height: 900), gap: 8, windows: ids,
        minimums: minimums)
      let result = BSPLayout.arrange(input)
      #expect(!result.tiles.isEmpty)
      for tile in result.tiles {
        let f = tile.frame
        #expect(f.origin.x.isFinite && f.origin.y.isFinite && f.width.isFinite && f.height.isFinite)
      }
    }
  }
}
