import ApplicationServices
import BallastCore
import Foundation
import Testing

@Suite struct ObservationSweepTests {
  private final class Worker {
    let mode = CFRunLoopMode(rawValue: "BallastSweep" as CFString)
    let sweep: ObservationSweep
    let updates = ObserverUpdates<Int, Int>()
    var snapshots = 0
    var scans: [Int32] = []
    var finishes = 0

    init() { sweep = ObservationSweep(loop: CFRunLoopGetCurrent(), mode: mode) }

    func tick(
      during: @escaping (Int32) -> Void = { _ in },
      current: @escaping () -> Bool = { true }
    ) {
      sweep.start(
        owners: { [2, 1, 3] }, priority: { $0 == 1 }, isCurrent: current, poll: updates.poll,
        snapshot: { self.snapshots += 1 },
        scan: { pid, _ in
          self.scans.append(pid)
          during(pid)
        }, finish: { _ in self.finishes += 1 })
    }

    func drain() {
      for _ in 0..<10 where sweep.running { CFRunLoopRunInMode(mode, 0, true) }
      #expect(!sweep.running)
    }
  }

  /// Same AX costs as ObserverBaselineTests.delayedBackgroundOwner, grouped by owner.
  @Test func commandsRunInOrderBeforeRemainingOwners() {
    let worker = Worker()
    var ms = 0
    let gate = OwnerGate(clock: { Double(ms) / 1000 })
    gate.logCooldown = { _ in }
    var reads = 0
    var commands: [Int] = []
    var delay = -1
    worker.tick { pid in
      for _ in 0..<(pid == 1 ? 2 : 1) {
        _ = gate.askAX(pid) {
          reads += 1
          if pid == 1 {
            let queued = ms
            worker.sweep.perform {
              delay = ms - queued
              commands.append(1)
              worker.tick()
            }
            worker.sweep.perform {
              #expect(worker.scans == [1])
              commands.append(2)
            }
          }
          ms += pid == 1 ? 300 : 10
          return .success
        }
      }
    }
    worker.drain()
    #expect(commands == [1, 2] && delay == 300)
    #expect(reads == 3 && gate.cooling == [1])
    #expect(worker.scans == [1, 2, 3] && worker.finishes == 1)
    print("yielded delayedOwner pollReads=\(reads) scriptedQueueMS=\(delay)")
  }

  private struct HungOwner {
    var delay = -1.0
    var expired = false
    var scansAtCommand: [Int32] = []
    var hungMessages = 0
    var requested: [Float] = []
    var value: Int?
    var cooling: [Int32] = []
    var healthy = false
  }

  /// Owner 1 hangs after two fast answers. A zero override inherits the one-second timeout.
  private func hungOwnerRun(bounded: Bool) -> HungOwner {
    let worker = Worker()
    var now = 0.0
    var timeout: Float = 0
    var out = HungOwner()
    let gate = OwnerGate(clock: { now }, started: { _ in 1 })
    gate.logCooldown = { _ in }
    var age = ActionAgeGate()

    func message(hung: Bool) -> AXError {
      if hung { out.hungMessages += 1 }
      now += hung ? Double(timeout == 0 ? 1 : timeout) : 0.03
      return hung ? .cannotComplete : .success
    }
    func batch() -> Int? {
      var answered = 0
      for hung in [false, false, true, true] {
        let result = gate.askAX(1, category: .list) {
          gate.withTimeout(set: { seconds in
            timeout = seconds
            if seconds != 0 { out.requested.append(seconds) }
            return .success
          }) { message(hung: hung) } ?? .failure
        }
        if result == .success { answered += 1 }
      }
      return answered
    }

    worker.tick { pid in
      guard pid == 1 else {
        _ = gate.askAX(pid) {
          now += 0.01
          return .success
        }
        return
      }
      let queued = ContinuousClock.now
      worker.sweep.perform {
        out.delay = now
        out.scansAtCommand = worker.scans
        age.run(
          queuedAt: queued, now: queued + .seconds(now), report: { _ in out.expired = true }
        ) {
          out.healthy =
            gate.askAX(9) {
              now += 0.005
              return .success
            } == .success
        }
      }
      if bounded {
        out.value = gate.discover(1, started: 1, sweep: worker.sweep, trusted: { true }, batch)
      } else {
        out.value = gate.complete(1, batch)
      }
    }
    worker.drain()
    out.cooling = gate.cooling
    #expect(worker.scans == [1, 2, 3] && worker.finishes == 1)
    return out
  }

  @Test func boundedHungOwnerLetsHealthyCommandStartBeforeNextOwner() {
    let before = hungOwnerRun(bounded: false)
    let after = hungOwnerRun(bounded: true)
    for run in [before, after] {
      #expect(run.scansAtCommand == [1])
      #expect(run.hungMessages == 1 && run.value == nil && run.cooling == [1])
    }
    #expect(before.delay >= 1.0 && before.requested.isEmpty && before.expired && !before.healthy)
    #expect(after.delay < 0.1 && after.healthy && !after.expired)
    #expect(after.requested.count == 3 && after.requested[2] < after.requested[0])
    print(
      "hungOwner beforeDelayMS=\(Int(before.delay * 1000)) "
        + "afterDelayMS=\(Int((after.delay * 1000).rounded())) "
        + "beforeHungReads=\(before.hungMessages) afterHungReads=\(after.hungMessages) "
        + "afterTimeoutsMS=\(after.requested.map { Int(($0 * 1000).rounded()) })")
  }

  @Test func idleAndInterruptedPollHaveTheSameWorkAndFocus() {
    let worker = Worker()
    var deliveries = 0
    var outlines = 0
    for busy in [false, true, false] {
      let before = worker.snapshots
      worker.tick { pid in
        if pid == 1 { worker.updates.activeWindow = 42 }
        if busy {
          worker.sweep.perform {
            #expect(worker.finishes == 1)
            worker.tick()
          }
        }
        worker.updates.request()
      }
      worker.drain()
      worker.updates.flush(
        snapshot: { 1 }, onChange: { _ in deliveries += 1 }, refreshFocus: { outlines += 1 })
      #expect(worker.snapshots - before == (busy ? 4 : 1))
    }
    #expect(worker.scans == Array(repeating: [1, 2, 3], count: 3).flatMap { $0 })
    #expect(worker.finishes == 3 && deliveries == 1 && outlines == 1)
  }

  @Test func continuousInputCannotStarveTheTailOrCompletion() {
    let worker = Worker()
    var commands = 0
    func input() {
      worker.sweep.perform {
        commands += 1
        if worker.sweep.running && commands < 20 { input() }
      }
    }
    worker.tick { if $0 == 1 { input() } }
    worker.drain()
    #expect(worker.scans == [1, 2, 3] && worker.finishes == 1)
    #expect(commands >= 3 && commands < 20)
  }

  enum Invalidation: CaseIterable { case pause, sleep, displays }

  @Test(arguments: Invalidation.allCases)
  func invalidationDiscardsTheTailEvenAfterResuming(_ event: Invalidation) {
    let worker = Worker()
    let epoch = DisplayEpoch()
    var timer = ObservationLoop.timer {}
    let original = timer
    let generation = epoch.issued
    worker.tick { _ in
      worker.sweep.perform {
        switch event {
        case .pause: timer = ObservationLoop.timer {}
        case .sleep: epoch.apply(epoch.issue())
        case .displays: epoch.issue()
        }
      }
    } current: {
      timer === original && !epoch.stale(since: generation)
    }
    worker.drain()
    #expect(worker.scans == [1] && worker.finishes == 0 && worker.snapshots == 1)
    worker.tick()
    #expect(worker.scans == [1, 1, 2, 3] && worker.finishes == 1)
  }

  @Test func pruningUsesPostCommandEvidenceForClosedAndReusedWindows() {
    let worker = Worker()
    var state = RecoveryState()
    let keys = (1...3).map { WindowKey(pid: Int32($0), started: 1, number: $0) }
    state.hidden = keys.map { RecoveryRecord(window: $0, restore: .zero) }
    var recovery = Recovery(state)
    var live = Set(keys.map(\.id))
    var starts: [Int32: Double] = [1: 1, 2: 1, 3: 1]
    worker.sweep.start(
      owners: { keys }, priority: { _ in false }, isCurrent: { true }, poll: worker.updates.poll,
      snapshot: { live },
      scan: { key, snapshot in
        if key.pid == 1 {
          worker.sweep.perform {
            live.remove(keys[0].id)
            starts[2] = 2
          }
        } else {
          #expect(!snapshot.contains(keys[0].id))
        }
      },
      finish: { snapshot in recovery.prune(started: { starts[$0] }, alive: snapshot) })
    worker.drain()
    #expect(recovery.leftover.hidden.map(\.window) == [keys[2]])
  }
}
