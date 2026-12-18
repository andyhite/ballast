import BallastCore
import CoreGraphics
import Testing

struct FocusRingTrackingTests {
  private let window = WindowID(pid: 1, number: 10)
  private let frame = CGRect(x: 100, y: 60, width: 800, height: 600)
  private var initial: WindowFrame { WindowFrame(window, frame) }
  private var moved: WindowFrame { WindowFrame(window, frame.offsetBy(dx: -150, dy: 20)) }

  private func renderedRing() -> FocusRingTracking {
    var ring = FocusRingTracking()
    _ = ring.show(initial, destination: nil)
    _ = ring.beginRender()
    _ = ring.finishRender(initial, panel: 42, width: 2)
    return ring
  }

  @Test func movingOnlyTheOriginSkipsRenderingUnlessTheMoveFails() {
    var ring = renderedRing()
    let effect = ring.show(moved, destination: nil)
    #expect(effect.move?.panel == 42)
    #expect(effect.move?.origin == CGPoint(x: -53, y: 77))
    #expect(!effect.scheduleRender)
    #expect(ring.requestRender() == true)
    #expect(ring.requestRender() == false)
    #expect(ring.beginRender().0 == moved)
  }

  @Test func destinationChangesMoveTheRingAndCoalescePreviewRenders() {
    var ring = renderedRing()
    let target = DropPreview(frame: frame, window: nil)
    let effect = ring.show(moved, destination: target)
    #expect(effect.move?.panel == 42)
    #expect(effect.scheduleRender)
    let latest = DropPreview(frame: frame, window: window)
    let next = ring.show(initial, destination: latest)
    #expect(next.move?.origin == CGPoint(x: 97, y: 57))
    #expect(!next.scheduleRender)
    let snapshot = ring.beginRender()
    #expect(snapshot.0 == initial)
    #expect(snapshot.1 == latest)
  }

  @Test(arguments: [true, false])
  func changingSizeOrWindowInvalidatesThePanelUntilTheNewRender(resize: Bool) {
    var ring = renderedRing()
    let next =
      resize
      ? WindowFrame(window, frame.insetBy(dx: 10, dy: 0))
      : WindowFrame(WindowID(pid: 1, number: 11), frame)
    #expect(ring.beginRender().0 == initial)
    let change = ring.show(next, destination: nil)
    #expect(change.move == nil)
    #expect(change.scheduleRender)
    let stale = ring.finishRender(initial, panel: 42, width: 2)
    #expect(stale.move == nil)
    let latest = WindowFrame(next.window, next.frame.offsetBy(dx: 10, dy: 15))
    let update = ring.show(latest, destination: nil)
    #expect(update.move == nil)
    #expect(!update.scheduleRender)
    #expect(ring.beginRender().0 == latest)
    let finished = ring.finishRender(latest, panel: 43, width: 2)
    #expect(finished.move == nil)
    #expect(ring.show(next, destination: nil).move?.panel == 43)
  }

  @Test func renderCatchesUpToAnOriginThatChangedWhileDrawing() {
    var ring = FocusRingTracking()
    #expect(ring.show(initial, destination: nil).scheduleRender)
    #expect(ring.beginRender().0 == initial)
    let update = ring.show(moved, destination: nil)
    #expect(update.move == nil)
    #expect(update.scheduleRender)
    let catchUp = ring.finishRender(initial, panel: 21, width: 4)
    #expect(catchUp.move?.panel == 21)
    #expect(catchUp.move?.origin == CGPoint(x: -55, y: 75))
    #expect(!catchUp.scheduleRender)
    #expect(ring.requestRender() == false)
    #expect(ring.beginRender().0 == moved)
  }

  @Test func failedCatchUpDuringRedrawCanQueueAnotherRender() {
    var ring = renderedRing()
    #expect(ring.beginRender().0 == initial)
    #expect(!ring.show(moved, destination: nil).scheduleRender)
    let catchUp = ring.finishRender(initial, panel: 42, width: 2)
    #expect(catchUp.move?.origin == CGPoint(x: -53, y: 77))
    #expect(ring.requestRender() == true)
    #expect(ring.beginRender().0 == moved)
  }

  @Test func losingFocusDiscardsThePanelEvenIfTheSameWindowReturns() {
    var ring = renderedRing()
    #expect(ring.show(nil, destination: nil).scheduleRender)
    #expect(ring.placed == nil)
    #expect(ring.beginRender().0 == nil)
    let returning = ring.show(initial, destination: nil)
    #expect(returning.move == nil)
    #expect(returning.scheduleRender)
  }

  @Test func raisingTheOutlinedWindowReordersOnceAndMovesNever() {
    var ring = renderedRing()
    #expect(!ring.show(moved, destination: nil).scheduleRender)
    #expect(ring.requestRender() == true)
    #expect(ring.beginRender().reorder == false)
    #expect(!ring.raised(WindowID(pid: 1, number: 11)).scheduleRender)
    let raise = ring.raised(window)
    #expect(raise.move == nil)
    #expect(raise.scheduleRender)
    // A second raise before the render adds no second ordering call.
    #expect(!ring.raised(window).scheduleRender)
    #expect(ring.beginRender().reorder == true)
    #expect(ring.beginRender().reorder == false)
    #expect(ring.show(initial, destination: nil).move?.panel == 42)
  }

  @Test func provenIdenticalFocusAndDestinationDoNothing() {
    var ring = renderedRing()
    let unchanged = ring.show(initial, destination: nil)
    #expect(unchanged.move == nil && !unchanged.scheduleRender)
    let target = DropPreview(frame: frame, window: nil)
    let preview = ring.show(initial, destination: target)
    #expect(preview.move == nil && preview.scheduleRender)
    let same = ring.show(initial, destination: target)
    #expect(same.move == nil && !same.scheduleRender)
  }

  @Test func movingAwayAndBackMovesBothTimes() {
    var ring = renderedRing()
    #expect(ring.show(moved, destination: nil).move != nil)
    #expect(ring.show(initial, destination: nil).move?.origin == CGPoint(x: 97, y: 57))
    #expect(ring.show(initial, destination: nil).move == nil)
  }

  @Test func failedMoveForgetsThePositionAndRetriesOnce() {
    var ring = renderedRing()
    #expect(ring.show(moved, destination: nil).move != nil)
    #expect(ring.moveFailed() == true)
    #expect(ring.moveFailed() == false)
    #expect(ring.placed == nil)
    #expect(ring.show(moved, destination: nil).move != nil)
  }

  @Test func renderThatSkippedItsMoveKeepsTheWorkersPosition() {
    var ring = renderedRing()
    _ = ring.show(moved, destination: nil)
    let snapshot = ring.beginRender()
    #expect(snapshot.placed == CGPoint(x: -53, y: 77))
    // The worker moved back mid-render; the skipped render must not overwrite that.
    _ = ring.show(initial, destination: nil)
    #expect(ring.finishRender(moved, panel: 42, width: 2, moved: false).move == nil)
    #expect(ring.placed == CGPoint(x: 97, y: 57))
  }

  @Test func renderedMoveRecordsItsOriginAndCatchesUp() {
    var ring = renderedRing()
    _ = ring.show(initial, destination: nil)
    _ = ring.beginRender()
    _ = ring.show(moved, destination: nil)
    #expect(ring.finishRender(initial, panel: 42, width: 2).move?.origin == CGPoint(x: -53, y: 77))
    #expect(ring.placed == CGPoint(x: -53, y: 77))
  }

  @Test func failedMoveWithAPendingDestinationCannotSuppressFallback() {
    var ring = renderedRing()
    let effect = ring.show(moved, destination: DropPreview(frame: frame, window: nil))
    #expect(effect.scheduleRender && effect.move != nil)
    #expect(ring.moveFailed() == false)
    #expect(ring.beginRender().placed == nil)
  }
}
