import CoreGraphics
import Testing

@testable import Ballast
@testable import BallastCore

@Suite struct AnchorStatusTests {
  typealias Span = LayoutGeometry.AnchorSpan

  private func span(
    _ length: CGFloat, requested: CGFloat?, _ constraint: Span.Constraint?
  ) -> Span {
    Span(origin: 0, length: length, requested: requested, constraint: constraint)
  }

  private func status(
    anchor: WindowAnchor?, width: Span? = nil, height: Span? = nil, outcome: Bool = true
  ) -> AnchorStatus? {
    let window = WindowSummary(
      id: WindowID(pid: 1, number: 1), app: "App", space: SpaceID(rawValue: 1), anchor: anchor,
      anchorOutcome: outcome ? .init(width: width, height: height) : nil)
    return AnchorStatus(window)
  }

  @Test func noAnchorHasNoStatus() {
    #expect(status(anchor: nil) == nil)
  }

  @Test func shortageNamesOthersAndPoints() throws {
    let s = try #require(
      status(
        anchor: WindowAnchor(width: 0.5, height: nil),
        width: span(500, requested: 600, .shortage)))
    #expect(
      s.lines == [
        "Width limited by other windows. Requested 50% (600 pt); available 500 pt."
      ])
    #expect(s.warning)
  }

  @Test func minimumSurplusAndSharedWarn() throws {
    let s = try #require(
      status(
        anchor: WindowAnchor(width: 0.1, height: 0.9),
        width: span(300, requested: 120, .minimum),
        height: span(700, requested: 600, .surplus)))
    #expect(s.lines.count == 2)
    #expect(
      s.lines[0] == "Width raised to an app’s minimum. Requested 10% (120 pt); actual 300 pt.")
    #expect(
      s.lines[1] == "Height expanded to fill the layout. Requested 90% (600 pt); actual 700 pt.")
    #expect(s.warning)
    let shared = try #require(
      status(
        anchor: WindowAnchor(width: nil, height: 0.5), height: span(500, requested: 450, .shared)))
    #expect(
      shared.lines == [
        "Height set by a shared span or group. Requested 50% (450 pt); actual 500 pt."
      ])
    #expect(shared.warning)
  }

  @Test func fitNamesEachAxisWithoutWarning() throws {
    let s = try #require(
      status(
        anchor: WindowAnchor(width: 0.5, height: 0.25),
        width: span(600, requested: 600.8, nil), height: span(200, requested: 200, nil)))
    #expect(s.lines == ["Width fits: 50% (600 pt).", "Height fits: 25% (200 pt)."])
    #expect(!s.warning)
  }

  @Test func suspensionAndMissingOutcomeDoNotWarn() throws {
    let suspended = try #require(
      status(
        anchor: WindowAnchor(width: 0.5, height: nil), width: span(1200, requested: 600, .suspended)
      )
    )
    #expect(suspended.lines == ["Width anchor suspended. Saved 50% (600 pt)."])
    #expect(!suspended.warning)
    let missing = try #require(
      status(anchor: WindowAnchor(width: nil, height: 0.5), outcome: false))
    #expect(missing.lines == ["Height anchor suspended. Saved 50%."])
    #expect(!missing.warning)
  }
}
