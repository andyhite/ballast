import BallastCore
import CoreGraphics
import Testing

private let window = WindowID(pid: 20, number: 201)

/// A screen in Cocoa coordinates with bars on.
private func screen(
  frame: CGRect, visible: CGRect, primaryHeight: CGFloat, cutoutTop: CGFloat = 0
) -> ScreenArea {
  ScreenArea(
    id: 1, frame: frame, visible: visible, primaryHeight: primaryHeight, bars: true,
    cutoutTop: cutoutTop)
}

/// Where a single Stack tile goes on `screen`.
private func tile(on screen: ScreenArea) -> CGRect? {
  StackLayout.arrange(
    LayoutInput(bounds: screen.visible, reserved: screen.reserved, windows: [window])
  ).tiles.first?.frame
}

@Suite struct BarStripTests {
  // A notched 1512x982 laptop: 33 pt menu bar, 32 pt camera housing, 70 pt Dock at the bottom.
  static let laptop = screen(
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visible: CGRect(x: 0, y: 70, width: 1512, height: 879), primaryHeight: 982, cutoutTop: 32)

  @Test func sitsBelowTheMenuBarAndTilesStartBelowIt() throws {
    let bar = try #require(Self.laptop.bar)
    #expect(bar == CGRect(x: 0, y: 33, width: 1512, height: ScreenArea.barHeight))
    #expect(Self.laptop.reserved == EdgeInsets(top: ScreenArea.barHeight))
    let frame = try #require(tile(on: Self.laptop))
    #expect(frame.minY >= bar.maxY)
    #expect(frame.maxY <= Self.laptop.visible.maxY)
  }

  @Test func clearsTheCameraHousingWhenTheMenuBarHides() throws {
    let hidden = screen(
      frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 70, width: 1512, height: 912), primaryHeight: 982, cutoutTop: 32)
    let bar = try #require(hidden.bar)
    #expect(hidden.reserved == EdgeInsets(top: 32 + ScreenArea.barHeight))
    #expect(bar.minY == 32)
    #expect(try #require(tile(on: hidden)).minY >= bar.maxY)
  }

  @Test func autoHideReservesNothingBelowTheMenuBarButKeepsTheCameraClearance() {
    #expect(Self.laptop.reserved(autoHide: true) == EdgeInsets())
    #expect(Self.laptop.reserved(autoHide: false) == Self.laptop.reserved)
    let hidden = screen(
      frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 70, width: 1512, height: 912), primaryHeight: 982, cutoutTop: 32)
    #expect(hidden.reserved(autoHide: true) == EdgeInsets(top: 32))
  }

  @Test func followsTheDockOnTheLeft() throws {
    let docked = screen(
      frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 70, y: 0, width: 1442, height: 949), primaryHeight: 982)
    #expect(
      docked.bar == CGRect(x: 70, y: 33, width: 1442, height: ScreenArea.barHeight))
  }

  @Test func sitsOnASecondaryDisplayWithANegativeOrigin() {
    // 2560x1440 left of the primary, hanging 200 pt below it.
    let left = screen(
      frame: CGRect(x: -2560, y: -200, width: 2560, height: 1440),
      visible: CGRect(x: -2560, y: -200, width: 2560, height: 1415), primaryHeight: 982)
    #expect(
      left.bar == CGRect(x: -2560, y: -233, width: 2560, height: ScreenArea.barHeight))
  }

  @Test func landsOnWholePoints() {
    let odd = screen(
      frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
      visible: CGRect(x: 0, y: 0, width: 1280, height: 775.5), primaryHeight: 800)
    #expect(odd.bar?.minY == 25)
  }

  @Test func isDroppedWhenTheWorkAreaWouldBeTooSmall() throws {
    let minimum = LayoutGeometry.minimumWorkArea.height
    let tight = screen(
      frame: CGRect(x: 0, y: 0, width: 800, height: 300),
      visible: CGRect(x: 0, y: 0, width: 800, height: minimum + ScreenArea.barHeight - 1),
      primaryHeight: 300)
    #expect(tight.bar == nil)
    #expect(tight.reserved == EdgeInsets())
    let fits = screen(
      frame: CGRect(x: 0, y: 0, width: 800, height: 300),
      visible: CGRect(x: 0, y: 0, width: 800, height: minimum + ScreenArea.barHeight),
      primaryHeight: 300)
    let bar = try #require(fits.bar)
    #expect(fits.reserved == EdgeInsets(top: ScreenArea.barHeight))
    #expect(try #require(tile(on: fits)).minY >= bar.maxY)
  }

  @Test func reservesNothingWithoutBars() {
    let plain = ScreenArea(
      id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 70, width: 1512, height: 879), primaryHeight: 982)
    #expect(plain.bar == nil)
    #expect(plain.reserved == EdgeInsets())
  }
}
