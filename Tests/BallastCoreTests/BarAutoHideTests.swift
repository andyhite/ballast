import BallastCore
import CoreGraphics
import Testing

struct BarAutoHideTests {
  private let over = CGPoint(x: -700, y: 720)
  private let edge = CGPoint(x: -700, y: 755)
  private let away = CGPoint(x: -700, y: 400)
  private var bar = BarAutoHide()

  init() {
    _ = bar.configure(enabled: true)
  }

  private func layout(_ phase: BarAutoHide.Phase) -> BarAutoHide.Layout {
    .init(
      panel: CGRect(x: -1200, y: 700, width: 1200, height: 64),
      spaces: CGRect(x: 440, y: 27, width: 154, height: 34),
      apps: CGRect(x: 606, y: 27, width: 34, height: 34), phase: phase)
  }

  @Test mutating func delaysFireOnceAndRepeatedMovementDoesNotRestartThem() {
    #expect(bar.track(edge, menuOpen: false, in: layout(.hidden)) == .schedule(.milliseconds(40)))
    #expect(bar.track(edge, menuOpen: false, in: layout(.hidden)) == nil)
    #expect(bar.expire() == true)
    #expect(bar.track(away, menuOpen: false, in: layout(.shown)) == .schedule(.milliseconds(350)))
    #expect(bar.track(away, menuOpen: false, in: layout(.shown)) == nil)
    #expect(bar.expire() == false)
    #expect(bar.expire() == nil)
  }

  @Test mutating func returningCancelsPendingHideButReversesDismissalImmediately() {
    _ = bar.track(away, menuOpen: false, in: layout(.shown))
    #expect(bar.track(over, menuOpen: false, in: layout(.shown)) == .cancel)
    #expect(bar.expire() == nil)
    _ = bar.track(away, menuOpen: false, in: layout(.shown))
    #expect(bar.expire() == false)
    #expect(bar.track(over, menuOpen: false, in: layout(.dismissing)) == .reveal)
    #expect(bar.expire() == nil)
  }

  @Test(arguments: [true, false])
  mutating func pressAndMenuEachHoldTheBar(press: Bool) {
    _ = bar.track(away, menuOpen: false, in: layout(.shown))
    bar.pressed = press
    #expect(bar.track(away, menuOpen: !press, in: layout(.shown)) == .cancel)
    #expect(bar.track(away, menuOpen: !press, in: layout(.shown)) == nil)
    #expect(bar.ignoresMouse(at: away, in: layout(.shown)) == !press)
    bar.pressed = false
    #expect(bar.track(away, menuOpen: false, in: layout(.shown)) == .schedule(.milliseconds(350)))
  }

  @Test func onlyShownIslandsReceiveClicks() {
    let gap = CGPoint(x: -600, y: 720)
    let app = CGPoint(x: -580, y: 720)
    #expect(bar.ignoresMouse(at: over, in: layout(.shown)) == false)
    #expect(bar.ignoresMouse(at: app, in: layout(.shown)) == false)
    #expect(bar.ignoresMouse(at: gap, in: layout(.shown)) == true)
    #expect(bar.ignoresMouse(at: over, in: layout(.hidden)) == true)
    #expect(bar.ignoresMouse(at: over, in: layout(.dismissing)) == true)
  }

  @Test func slidingIslandOverTheMenuBarDoesNotInterceptClicks() {
    let sliding = BarAutoHide.Layout(
      panel: CGRect(x: -1200, y: 700, width: 1200, height: 64),
      spaces: CGRect(x: 440, y: 0, width: 154, height: 34), apps: .null, phase: .shown)
    #expect(bar.ignoresMouse(at: edge, in: sliding) == true)
  }

  @Test mutating func changingModeCancelsTheDelayAndReleasesThePress() {
    _ = bar.track(edge, menuOpen: false, in: layout(.hidden))
    bar.pressed = true
    #expect(bar.configure(enabled: false) == .shown)
    #expect(!bar.pressed)
    #expect(bar.expire() == nil)
    #expect(bar.ignoresMouse(at: away, in: layout(.shown)) == nil)
    #expect(bar.configure(enabled: true) == .hidden)
  }
}
