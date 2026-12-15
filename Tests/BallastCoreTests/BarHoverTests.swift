import BallastCore
import CoreGraphics
import Testing

struct BarHoverTests {
  private let panel = CGRect(x: -1200, y: 700, width: 1200, height: 64)

  private let spaces = CGRect(x: 440, y: 27, width: 154, height: 34)
  private let apps = CGRect(x: 606, y: 27, width: 34, height: 34)

  @Test func unequalIslandsHaveEqualMarginsAcrossEntireMenuHeight() {
    func action(_ x: CGFloat, _ y: CGFloat) -> BarHover {
      BarHover.action(
        at: CGPoint(x: x, y: y), panel: panel, spaces: spaces, apps: apps,
        visible: false, dismissing: false, engaged: false)
    }
    // The 200pt pair spans -760 ... -560, not the center of the display.
    #expect(action(-790, 740) == .reveal)
    #expect(action(-600, 752) == .reveal)
    #expect(action(-530, 764) == .reveal)
    #expect(action(-791, 750) == .stay)
    #expect(action(-529, 750) == .stay)
    #expect(action(-600, 765) == .stay)
    #expect(action(-600, 739) == .stay)
  }

  @Test func missingAppBarDoesNotLeaveAnInvisibleTarget() {
    func action(_ x: CGFloat) -> BarHover {
      BarHover.action(
        at: CGPoint(x: x, y: 755), panel: panel, spaces: spaces, apps: .null,
        visible: false, dismissing: false, engaged: false)
    }
    #expect(action(-583) == .reveal)
    #expect(action(-582) == .stay)
  }

  @Test func wideAndEdgeIslandsExtendTheTargetWithoutActivatingEmptyGaps() {
    func action(_ x: CGFloat) -> BarHover {
      BarHover.action(
        at: CGPoint(x: x, y: 755), panel: panel,
        spaces: CGRect(x: 8, y: -36, width: 384, height: 34),
        apps: CGRect(x: 1100, y: -36, width: 92, height: 34),
        visible: false, dismissing: false, engaged: false)
    }
    #expect(action(-980) == .reveal)
    #expect(action(-751) == .reveal)
    #expect(action(-750) == .stay)
    #expect(action(-600) == .stay)
    #expect(action(-200) == .stay)
    #expect(action(-50) == .reveal)
    #expect(action(0) == .stay)
  }

  @Test func slideStartsAtDisplayEdgeAndLeavesDropTargetsInPlace() throws {
    let screen = ScreenArea(
      id: 2, frame: CGRect(x: -1200, y: 0, width: 1200, height: 764),
      visible: CGRect(x: -1200, y: 0, width: 1200, height: 740), primaryHeight: 900, bars: true)
    let canvas = try #require(screen.barPanel(autoHide: true))
    #expect(ScreenArea.flip(canvas, 900) == panel)
    #expect(canvas.minY == screen.frame.minY)
    #expect(canvas.maxY == screen.bar?.maxY)
    #expect(screen.barPanel(autoHide: false) == screen.bar)
    let strip = try #require(screen.bar)
    #expect(canvas.minY + 27 == strip.minY + 3)
  }

  @Test func hiddenSystemMenuStillHasTwelvePointTarget() {
    let strip = CGRect(x: 0, y: 800, width: 1000, height: 40)
    #expect(
      BarHover.action(
        at: CGPoint(x: 500, y: 828), panel: strip, spaces: spaces, apps: .null,
        visible: false, dismissing: false, engaged: false) == .reveal)
  }

  @Test func crossingGapsOrUsingMenusAndDragsKeepsBarsOpen() {
    func action(_ y: CGFloat, engaged: Bool = false) -> BarHover {
      BarHover.action(
        at: CGPoint(x: -600, y: y), panel: panel, spaces: spaces, apps: apps,
        visible: true, dismissing: false, engaged: engaged)
    }
    #expect(action(720) == .stay)
    #expect(action(688) == .stay)
    #expect(action(687) == .hide)
    #expect(action(400, engaged: true) == .stay)
    #expect(action(745) == .stay)
    #expect(action(764) == .stay)
    #expect(action(765) == .hide)
  }

  @Test func visibleAndDismissingBarsUseTheSameHorizontalBoundary() {
    func action(_ x: CGFloat, visible: Bool) -> BarHover {
      BarHover.action(
        at: CGPoint(x: x, y: 715), panel: panel, spaces: spaces, apps: apps,
        visible: visible, dismissing: !visible, engaged: false)
    }
    #expect(action(-530, visible: false) == .reveal)
    #expect(action(-529, visible: false) == .stay)
    #expect(action(-790, visible: true) == .stay)
    #expect(action(-791, visible: true) == .hide)
  }
}
