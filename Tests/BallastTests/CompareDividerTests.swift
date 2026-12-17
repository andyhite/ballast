import AppKit
import BallastCore
import Testing

@testable import Ballast

private let a = WindowID(pid: 1, number: 1)
private let b = WindowID(pid: 1, number: 2)

@MainActor
private final class Owner {
  var split: CompareSplit
  var deltas: [CGFloat] = []
  var divider: CompareDivider!

  init(gap: CGFloat = 0, minimums: [WindowID: CGSize] = [:]) throws {
    _ = NSApplication.shared
    let input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 600), reserved: EdgeInsets(), gap: gap,
      windows: [a, b], minimums: minimums, frames: [:])
    split = try CompareSplit(input: input, left: a, right: b)
    divider = CompareDivider(split: split, primaryHeight: 600) { [unowned self] delta in
      deltas.append(delta)
    }
  }

  /// The controller's write lands later: apply everything sent so far, then publish.
  func settle() {
    for d in deltas { split.resize(by: d) }
    deltas = []
    divider.update(split: split, primaryHeight: 600)
  }

  var view: DividerView { divider.contentView as! DividerView }
}

@MainActor @Suite struct CompareDividerTests {
  @Test func zeroGapStillHasAGrabbableHandleAtTheDivider() throws {
    let o = try Owner()
    #expect(o.divider.frame.width == CompareDivider.minimumWidth)
    #expect(o.divider.frame.midX == o.split.dividerX)
    #expect(o.divider.frame.height == 600)
  }

  @Test func wideGapIsTheHandle() throws {
    let o = try Owner(gap: 20)
    #expect(o.divider.frame.width == 20)
  }

  @Test func dragSendsOnlyTheMovementStillOwedWhileWritesAreAsync() throws {
    let o = try Owner()
    o.view.beginDrag(atScreenX: 503)  // grabbed 3pt right of the center
    o.view.drag(toScreenX: 543)
    o.view.drag(toScreenX: 553)  // no settle in between: panel has not moved yet
    o.split.resize(by: 40)
    o.divider.update(split: o.split, primaryHeight: 600)
    o.view.drag(toScreenX: 558)
    #expect(o.deltas == [40, 10, 5])
    o.deltas.removeFirst()
    o.settle()
    #expect(o.split.dividerX == 555)
    o.view.drag(toScreenX: 558)
    #expect(o.deltas.isEmpty)
  }

  @Test func dragStopsAtLimitAndComesBackWithoutDeadTravel() throws {
    let o = try Owner(minimums: [a: CGSize(width: 300, height: 50)])
    o.view.beginDrag(atScreenX: 500)
    o.view.drag(toScreenX: -4000)
    o.settle()
    #expect(o.split.left.width == 300)
    o.view.drag(toScreenX: -3990)  // still far past the limit: nothing to send
    #expect(o.deltas.isEmpty)
    o.view.beginDrag(atScreenX: 300)
    o.view.drag(toScreenX: 310)
    #expect(o.deltas == [10])
  }

  @Test func dragTracksANewlyDiscoveredMinimumWithoutJumpingBack() throws {
    let o = try Owner()
    o.view.beginDrag(atScreenX: 500)
    o.view.drag(toScreenX: 200)
    #expect(o.deltas == [-300])
    let limited = try Owner(minimums: [a: CGSize(width: 450, height: 50)])
    limited.split.resize(by: -300)
    o.divider.update(split: limited.split, primaryHeight: 600)
    o.view.drag(toScreenX: 210)
    #expect(o.deltas == [-300])
    o.view.drag(toScreenX: 460)
    #expect(o.deltas == [-300, 10])
  }

  @Test func pinnedDividerSendsNothingAndRefusesAccessibilityAdjustment() throws {
    let o = try Owner(minimums: [:])
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 600), reserved: EdgeInsets(), gap: 0,
      windows: [a, b], minimums: [:], frames: [a: CGRect(x: 0, y: 0, width: 400, height: 300)])
    input.outerGap = 0
    let pinned = try CompareSplit(
      input: input, left: a, right: b, fixed: [a])
    o.divider.update(split: pinned, primaryHeight: 600)
    o.view.beginDrag(atScreenX: o.divider.frame.midX)
    o.view.drag(toScreenX: 900)
    #expect(o.deltas.isEmpty)
    #expect(!o.view.accessibilityPerformIncrement())
  }

  @Test func accessibilityIncrementAndDecrementMoveByAStep() throws {
    let o = try Owner()
    #expect(o.view.accessibilityRole() == .splitter)
    #expect(o.view.accessibilityPerformIncrement())
    #expect(o.view.accessibilityPerformDecrement())
    #expect(o.deltas == [CompareDivider.step, -CompareDivider.step])
  }

  @Test func accessibilityValueIsLeftSharePercentInitiallyAndAfterChanges() throws {
    let o = try Owner(gap: 50)
    #expect(o.view.accessibilityValue() as? String == "50%")
    o.view.beginDrag(atScreenX: o.view.split.dividerX)
    o.view.drag(toScreenX: o.view.split.dividerX + 85)
    o.settle()
    #expect(o.view.accessibilityValue() as? String == "60%")
  }

  @Test func rendersAVisibleLineOverATransparentHandle() throws {
    let o = try Owner()
    let view = o.view
    view.frame = CGRect(x: 0, y: 0, width: 8, height: 40)
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let center = try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
    #expect(center.alphaComponent > 0)
    let edge = try #require(rep.colorAt(x: 0, y: 20))
    #expect(edge.alphaComponent == 0)
  }
}
