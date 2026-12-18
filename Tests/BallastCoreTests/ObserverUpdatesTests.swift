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

  @Test func coolingAndRecoveryReachTheMenuWithAnUnchangedListing() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    let updates = ObserverUpdates<TroubleState, Int>()
    var delivered: [[Int32: String]] = []
    func poll() {
      updates.poll { updates.request() }
      updates.flush(
        snapshot: {
          TroubleState(cooling: gate.cooling, concealer: Concealer(), pending: []) { _ in "Editor" }
        }, onChange: { delivered.append($0.unresponsive) }, refreshFocus: {})
    }
    poll()
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    poll()
    poll()
    now += OwnerGate.cooldown
    _ = gate.ask(1) { Result<Void, FrameError>.success(()) }
    poll()
    #expect(delivered == [[:], [1: "Editor"], [:]])
  }

  @Test func liveFocusWinsOverLateHintsAndHiddenOutline() throws {
    var (session, desktop) = try SpaceTransitionTests().start()
    let first = WindowID(pid: 10, number: 1)
    let second = WindowID(pid: 10, number: 2)
    let updates = ObserverUpdates<WindowID?, WindowID>()
    var border = DesktopOutline()
    var probes = 0
    var frames = 0
    var delivered: [WindowID?] = []
    for live in [first, second, first] {
      if live == second { border.receive(.enter) } else { border.receive(.exit) }
      for _ in 0..<3 { updates.requestFocus(from: first.pid) }
      updates.resolveFocus(
        known: { _ in
          probes += 1
          return (live, live)
        },
        focus: { id in
          _ = session.focus(id, desktop: desktop)
          updates.request()
        }, discover: { _ in Issue.record("Unexpected listing") },
        refresh: { sample in
          #expect(sample?.0 == live)
          if !border.exposed { frames += 1 }
        })
      updates.flush(
        snapshot: { session.model.focusTarget }, onChange: { delivered.append($0) },
        refreshFocus: { Issue.record("Repeated focus probe") })
      #expect(updates.activeWindow == live && session.model.focusTarget == live)
    }
    #expect(delivered == [first, second, first] && probes == 3 && frames == 2)
  }

  @Test func mixedOwnersDiscoverOnceAndCommandInvalidatesTheOutline() {
    let updates = ObserverUpdates<Int, Int>()
    var listings: [Int32] = []
    var refreshes = 0
    for pid: Int32 in [10, 20, 10, 20] { updates.requestFocus(from: pid) }
    func drain() {
      updates.resolveFocus(
        known: { _ in
          Issue.record("Ambiguous owners")
          return nil
        },
        focus: { _ in Issue.record("Unverified focus") },
        discover: { owners in
          listings.append(contentsOf: owners)
          updates.request()
        },
        refresh: { sample in
          #expect(sample == nil)
          refreshes += 1
        })
    }
    drain()
    updates.request()
    drain()
    updates.flush(snapshot: { 1 }, onChange: { _ in }, refreshFocus: { refreshes += 1 })
    #expect(listings == [10, 20] && refreshes == 2)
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
