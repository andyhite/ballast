import BallastCore
import CoreGraphics
import Testing

struct BarHoverTests {
  private let strip = CGRect(x: -1200, y: 700, width: 1200, height: 40)

  @Test func onlyRevealBelowMenuOnPointerDisplay() {
    func action(_ x: CGFloat, _ y: CGFloat) -> BarHover {
      BarHover.action(
        at: CGPoint(x: x, y: y), strip: strip, visible: false, dismissing: false, engaged: false)
    }
    #expect(action(-1200, 740) == .reveal)
    #expect(action(-1, 734) == .reveal)
    #expect(action(0, 738) == .stay)
    #expect(action(-600, 741) == .stay)
    #expect(action(-600, 733) == .stay)
  }

  @Test func crossingGapsOrUsingMenusAndDragsKeepsBarsOpen() {
    func action(_ y: CGFloat, engaged: Bool = false) -> BarHover {
      BarHover.action(
        at: CGPoint(x: -600, y: y), strip: strip, visible: true, dismissing: false,
        engaged: engaged)
    }
    #expect(action(720) == .stay)
    #expect(action(688) == .stay)
    #expect(action(687) == .hide)
    #expect(action(400, engaged: true) == .stay)
    #expect(action(745) == .hide)
  }

  @Test func returningToIslandDuringDismissalReversesIt() {
    let action = BarHover.action(
      at: CGPoint(x: -400, y: 715), strip: strip, visible: false, dismissing: true, engaged: false)
    #expect(action == .reveal)
  }
}
