import BallastCore
import CoreGraphics
import Testing

private let frame = CGRect(x: 100, y: 60, width: 800, height: 600)

@Test func outlinesTheFocusedWindowsActualFrame() {
  #expect(FocusOutline.frame(of: .init(managed: true, frame: frame)) == frame)
}

@Test(arguments: [
  FocusOutline.Focused?.none,
  .init(managed: false, frame: frame),
  .init(managed: true, concealed: true, frame: frame),
  .init(managed: true, minimized: true, frame: frame),
  .init(managed: true, fullscreen: true, frame: frame),
  .init(managed: true, frame: nil),
  .init(managed: true, frame: CGRect(x: 100, y: 60, width: 0, height: 600)),
])
func hidesTheOutline(_ focused: FocusOutline.Focused?) {
  #expect(FocusOutline.frame(of: focused) == nil)
}

@Test func ringSitsJustOutsideTheWindowInCocoaCoordinates() {
  // Primary 1440×900: Accessibility y = 60 from the top is Cocoa y = 900 - 660 = 240.
  #expect(
    FocusOutline.ring(around: frame, width: 2, primaryHeight: 900)
      == CGRect(x: 98, y: 238, width: 804, height: 604))
}

@Test func ringFollowsAWindowOnADisplayLeftOfAndAboveThePrimary() {
  let window = CGRect(x: -1900, y: -1000, width: 1000, height: 700)
  #expect(
    FocusOutline.ring(around: window, width: 3, primaryHeight: 900)
      == CGRect(x: -1903, y: 1197, width: 1006, height: 706))
}
