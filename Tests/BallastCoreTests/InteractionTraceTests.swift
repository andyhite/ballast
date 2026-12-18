import ApplicationServices
import Foundation
import Synchronization
import Testing

@testable import BallastCore

final class Recording: Sendable {
  private let entries = Mutex<[InteractionTrace.Event]>([])
  var events: [InteractionTrace.Event] { entries.withLock { $0 } }
  var outcomes: [InteractionTrace.Outcome] {
    events.compactMap {
      guard case .outcome(let outcome) = $0 else { return nil }
      return outcome
    }
  }

  func trace() -> InteractionTrace {
    InteractionTrace { event in self.entries.withLock { $0.append(event) } }
  }
}

@Suite struct InteractionTraceTests {
  @Test func submissionCanFollowWorkerCompletionAndIsCountedOnce() async {
    let recording = Recording()
    let trace = recording.trace().measure(.shortcut) { InteractionTrace.enqueue() }
    await Task.detached {
      InteractionTrace.execute(trace) {
        #expect(InteractionTrace.current === trace)
      }
    }.value
    await MainActor.run {
      InteractionTrace.interval(.overlay, using: trace) {
        InteractionTrace.current?.feedback()
        trace?.feedback()
      }
    }
    #expect(
      recording.events == [
        .begin(.shortcut), .begin(.queue), .end(.shortcut, .init()), .end(.queue, .init()),
        .begin(.command), .end(.command, .init()), .outcome(.completed), .begin(.overlay),
        .firstSubmission, .end(.overlay, .init()),
      ])
  }

  @Test @MainActor func toggleWaitsForTheLateMainDecision() async {
    for expected: InteractionTrace.Outcome in [.completed, .refused, .dropped, .expired] {
      var lifecycle = ManagementLifecycle()
      _ = lifecycle.handle(.trust(true))
      var drag = DragActionGate()
      var age = ActionAgeGate()
      let now = ContinuousClock.now
      let recording = Recording()
      let trace = recording.trace().measure(.shortcut) { InteractionTrace.enqueue() }
      let requested = lifecycle.tiling
      var decisions = 0
      InteractionTrace.execute(trace) {
        age.run(
          queuedAt: expected == .expired ? now - .seconds(2) : now, now: now, report: { _ in }
        ) {
          InteractionTrace.decideOnMain {
            decisions += 1
            #expect(InteractionTrace.current === trace)
            guard lifecycle.tiling == requested else {
              InteractionTrace.current?.finish(.dropped)
              return
            }
            guard drag.allows(report: { _ in }) else { return }
            #expect(lifecycle.handle(.toggle) == .pause)
          }
        }
      }
      var worker: [InteractionTrace.Event] = [
        .begin(.shortcut), .begin(.queue), .end(.shortcut, .init()), .end(.queue, .init()),
        .begin(.command),
      ]
      if expected == .expired { worker.append(.outcome(.expired)) }
      worker.append(.end(.command, .init()))
      #expect(recording.events == worker)

      // Change the gate after worker return but before the main queue can run its callback.
      if expected == .refused { drag.window = WindowID(pid: 1, number: 1) }
      if expected == .dropped { _ = lifecycle.handle(.toggle) }
      await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
      #expect(decisions == (expected == .expired ? 0 : 1))
      #expect(recording.outcomes == [expected])
      let paused = expected == .completed || expected == .dropped
      #expect(lifecycle.tiling == (paused ? .restoring : .active))
    }
  }

  @Test func synchronousShortcutsFinishUnlessTheyPassedOwnershipToTheWorker() {
    let local = Recording()
    local.trace().measure(.shortcut) { InteractionTrace.current?.feedback() }
    #expect(
      local.events == [
        .begin(.shortcut), .firstSubmission, .end(.shortcut, .init()), .outcome(.completed),
      ])

    let queued = Recording()
    queued.trace().measure(.shortcut) {
      InteractionTrace.execute(InteractionTrace.enqueue()) {
        InteractionTrace.current?.finish(.refused)
      }
    }
    #expect(queued.outcomes == [.refused])
  }

  @Test func cancelledBeforeWorkerStartClosesOnlyTheQueue() {
    let recording = Recording()
    recording.trace().measure(.shortcut) { _ = InteractionTrace.enqueue() }
    #expect(
      recording.events == [
        .begin(.shortcut), .begin(.queue), .end(.shortcut, .init()), .end(.queue, .init()),
        .outcome(.cancelled),
      ])
  }

  @Test func expirationRefusalAndStaleRepeatAreDistinctAndBalanced() {
    var age = ActionAgeGate()
    let now = ContinuousClock.now
    var drag = DragActionGate()
    drag.window = WindowID(pid: 1, number: 1)
    for outcome: InteractionTrace.Outcome in [.expired, .expired, .refused, .dropped] {
      let recording = Recording()
      let trace = recording.trace().measure(.shortcut) { InteractionTrace.enqueue() }
      if outcome == .dropped { drag.window = nil }
      InteractionTrace.execute(trace) {
        age.run(
          queuedAt: outcome == .expired ? now - .seconds(2) : now, now: now, report: { _ in },
          dropped: { trace?.finish(.dropped) }
        ) {
          #expect(!drag.allows(heldSince: 0, report: { _ in }))
        }
      }
      #expect(
        recording.events.suffix(4) == [
          .end(.queue, .init()), .begin(.command), .outcome(outcome), .end(.command, .init()),
        ])
    }
  }

  @Test func onlyCommandsReportRefusalFromSharedWork() {
    var drag = DragActionGate()
    drag.window = WindowID(pid: 1, number: 1)
    let recording = Recording()
    let trace = recording.trace()
    func attempt() {
      #expect(!drag.allows(report: { _ in }))
    }
    trace.measure(.poll, attempt)
    #expect(recording.events == [.begin(.poll), .end(.poll, .init())])
    trace.measure(.shortcut, attempt)
    #expect(
      recording.events.suffix(3) == [
        .begin(.shortcut), .outcome(.refused), .end(.shortcut, .init()),
      ])
  }

  @Test func intervalsCountSubmittedMessagesNotCooldownSkips() {
    let recording = Recording()
    let trace = recording.trace()
    let gate = OwnerGate(clock: { 0 })
    gate.logCooldown = { _ in }
    trace.measure(.focus) {
      _ = gate.askAX(1) { .success }
      _ = WindowIdentity<Int> { _, number in
        number = 3
        return .success
      }.number(of: 2, owner: 1, gate: gate)
      var registration = AppNotifications()
      registration.register(1, gate: gate) { _ in .success }
      trace.measure(.motion) {
        _ = gate.askAX(1, category: .frameRead) { .success }
        _ = gate.withoutEnhancedUI(
          1, set: { _ in .success },
          write: { gate.send(1, category: .frameWrite) { .cannotComplete } })
        gate.send(1, category: .action) {
          Issue.record("Owner still cooling")
          return .success
        }
      }
      gate.send(2, category: .action) { .success }
    }
    let motion = InteractionTrace.Counts(write: 2, frameRead: 1, frameWrite: 1)
    #expect(recording.events.contains(.end(.motion, motion)))
    #expect(recording.events.filter { $0 == .firstSubmission }.count == 1)
    #expect(
      trace.counts
        == .init(
          read: 1, write: 2, identity: 1, notification: 4, action: 1, frameRead: 1, frameWrite: 1))
    #expect(recording.events.last == .end(.focus, trace.counts))
  }

  @Test func onlyLatestCoalescedUpdateReachesTheOverlay() {
    let first = Recording()
    let last = Recording()
    let updates = ObserverUpdates<Int, Int>()
    var tracking = FocusRingTracking()
    for recording in [first, last] {
      recording.trace().measure(.focus) {
        updates.request()
        _ = tracking.show(nil, destination: nil)
      }
    }
    updates.flush(
      snapshot: { 1 },
      onChange: { _ in
        #expect(InteractionTrace.current === tracking.pendingTrace)
        InteractionTrace.current?.feedback()
      }, refreshFocus: {})
    _ = tracking.beginRender()
    #expect(tracking.pendingTrace == nil)
    #expect(!first.events.contains(.firstSubmission))
    #expect(last.events.contains(.firstSubmission))
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["BALLAST_SIGNPOSTS"] != "1"))
  func disabledTracingDoesNotSampleOrAddGateClockReads() {
    var samples = 0
    let gate = OwnerGate(clock: {
      samples += 1
      return 0
    })
    let repetitions = 10_000
    let elapsed = ContinuousClock().measure {
      for _ in 0..<repetitions {
        InteractionTrace.interval(.motion) { _ = gate.askAX(1) { .success } }
      }
    }
    #expect(InteractionTrace.live() == nil)
    #expect(samples == repetitions * 2)
    print(
      "disabled: \(repetitions) intervals + requests in \(elapsed), gate clock reads=\(samples)")
  }
}
