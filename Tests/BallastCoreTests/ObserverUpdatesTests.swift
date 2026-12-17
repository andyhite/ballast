import BallastCore
import Foundation
import Testing

@Suite struct ObserverUpdatesTests {
  @Test func unchangedPollSkipsDeliveryAndFocusUnlessTheActiveWindowMoved() {
    let updates = ObserverUpdates<Int, Int>()
    var delivered: [Int] = []
    var reads = 0
    func tick(state: Int, focus: Int?) {
      updates.poll {
        updates.activeWindow = focus
        updates.request()
      }
      updates.flush(
        snapshot: { state }, onChange: { delivered.append($0) }, refreshFocus: { reads += 1 })
    }
    for _ in 0...3 { tick(state: 1, focus: 10) }
    #expect(delivered == [1] && reads == 1)
    tick(state: 1, focus: 20)
    tick(state: 1, focus: nil)
    #expect(delivered == [1] && reads == 3)
    tick(state: 2, focus: nil)
    #expect(delivered == [1, 2] && reads == 4)
    updates.request()
    tick(state: 2, focus: nil)
    #expect(delivered == [1, 2, 2] && reads == 5)
  }

  @Test func oneTurnDeliversOnlyTheFinalSnapshot() {
    let loop = CFRunLoopGetCurrent()
    let mode = CFRunLoopMode(rawValue: "BallastObserverUpdatesTests" as CFString)
    let timer = ObservationLoop.timer { Issue.record("Unexpected reconcile") }
    #expect(CFRunLoopTimerGetInterval(timer) == 2)
    #expect(CFRunLoopTimerGetTolerance(timer) > 0)
    CFRunLoopAddTimer(loop, timer, mode)
    defer { CFRunLoopTimerInvalidate(timer) }
    let updates = ObserverUpdates<Int, Int>()
    var state = 0
    var delivered: [Int] = []
    var reads = 0
    let observer = ObservationLoop.onTurnEnd {
      updates.flush(
        snapshot: { state }, onChange: { delivered.append($0) }, refreshFocus: { reads += 1 })
    }
    CFRunLoopAddObserver(loop, observer, mode)
    defer { CFRunLoopObserverInvalidate(observer) }
    for _ in 1...3 {
      CFRunLoopPerformBlock(loop, mode.rawValue) {
        state += 1
        updates.request()
      }
    }
    CFRunLoopRunInMode(mode, 0, true)
    #expect(delivered == [3] && reads == 1)
  }
}
