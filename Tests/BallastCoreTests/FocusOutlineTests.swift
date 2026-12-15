import BallastCore
import CoreGraphics
import Testing

private let frame = CGRect(x: 100, y: 60, width: 800, height: 600)

@Test func outlinesTheFocusedWindowsActualFrame() {
  #expect(FocusOutline.frame(of: .init(managed: true, frame: frame)) == frame)
}

/// Discord on display 2: its process reports pid -1 but WindowServer owns the window as 123.
/// The focused window must resolve to the tracked one, so the outline follows it.
@Test func focusedWindowWithAMismatchedPidResolvesToTheTrackedWindow() {
  let discord = WindowID(pid: 123, number: 77)
  let messages = WindowID(pid: 50, number: 76)
  var tracker = WindowTracker()
  var model = SpaceModel(names: ["One", "Two"])
  model.apply(tracker.reconcile(pid: 50, listed: [messages], alive: [messages, discord]))
  model.apply(tracker.reconcile(pid: 123, listed: [discord], alive: [messages, discord]))
  let onDisplay2 = CGRect(x: 5040, y: 58, width: 1680, height: 1832)
  for reported: Int32 in [-1, 0, 999] {
    let id = tracker.window(numbered: 77, reported: reported)
    #expect(id == discord)
    let focused = FocusOutline.Focused(
      managed: model.spaceID(containing: id) != nil, frame: onDisplay2)
    #expect(FocusOutline.frame(of: focused) == onDisplay2)
  }
  #expect(tracker.window(numbered: 76, reported: 50) == messages)
  // A window Ballast never tracked (an excluded app, a panel) keeps its reported owner: no ring.
  let untracked = tracker.window(numbered: 90, reported: -1)
  #expect(untracked == WindowID(pid: -1, number: 90))
  #expect(model.spaceID(containing: untracked) == nil)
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
      == CGRect(x: 97, y: 237, width: 806, height: 606))
}

@Test func ringFollowsAWindowOnADisplayLeftOfAndAboveThePrimary() {
  let window = CGRect(x: -1900, y: -1000, width: 1000, height: 700)
  #expect(
    FocusOutline.ring(around: window, width: 3, primaryHeight: 900)
      == CGRect(x: -1904, y: 1196, width: 1008, height: 708))
}

@Test(arguments: [2, 4] as [CGFloat])
func evenTheInnerEdgeOfTheStrokeClearsTheWindow(width: CGFloat) {
  let ring = FocusOutline.ring(around: frame, width: width, primaryHeight: 900)
  let inside = ring.insetBy(dx: width, dy: width)
  let window = ScreenArea.flip(frame, 900)
  #expect(inside.minX < window.minX && inside.minY < window.minY)
  #expect(inside.maxX > window.maxX && inside.maxY > window.maxY)
}

@Test(arguments: [1, 2, 5, 8] as [CGFloat], [false, true])
func theDashedStrokeCoversTheFocusRingsBand(thickness: CGFloat, contrast: Bool) {
  let width = FocusOutline.width(thickness, increaseContrast: contrast)
  #expect(width == (contrast ? thickness + 2 : thickness))
  let ring = FocusOutline.ring(around: frame, width: width, primaryHeight: 900)
  let window = ScreenArea.flip(frame, 900)
  // The solid ring is the band between these two rectangles.
  let inner = window.insetBy(dx: -FocusOutline.clearance, dy: -FocusOutline.clearance)
  // A stroke centered on the middle path spans half its width to either side.
  let center = window.insetBy(
    dx: -FocusOutline.centerOutset(width: width), dy: -FocusOutline.centerOutset(width: width))
  #expect(center.insetBy(dx: -width / 2, dy: -width / 2) == ring)
  #expect(center.insetBy(dx: width / 2, dy: width / 2) == inner)
}
