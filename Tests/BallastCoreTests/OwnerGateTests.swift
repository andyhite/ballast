import ApplicationServices
import BallastCore
import Foundation
import Testing

@Suite struct OwnerGateTests {
  @Test func discoveryBoundsEachReceiverButLeavesFocusAndSubsequentCommandsAlone() {
    var now = 0.0
    let gate = OwnerGate(clock: { now }, started: { _ in 1 })
    let sweep = ObservationSweep(loop: CFRunLoopGetCurrent())
    let limit = OwnerGate.discoveryTimeout
    var overrides: [Float] = []
    func answer(_ elapsed: Double) -> AXError {
      gate.askAX(1) {
        gate.withTimeout(set: { seconds in
          overrides.append(seconds)
          return .success
        }) {
          now += elapsed
          return AXError.success
        } ?? .failure
      }
    }
    let healthy = gate.discover(
      1, started: 1, sweep: sweep, trusted: { true },
      {
        [answer(limit - 0.001), answer(limit - 0.001)]
      })
    #expect(healthy == [.success, .success])
    #expect(overrides == [Float(limit), 0, Float(limit), 0])
    let focus = gate.discover(1, started: 1, sweep: nil, trusted: { true }, { answer(0.2) })
    #expect(focus == .success)
    #expect(answer(0.2) == .success && overrides.count == 4)

    let late = gate.discover(
      1, started: 1, sweep: sweep, trusted: { true },
      {
        [answer(limit + 0.001), answer(0)]
      })
    #expect(late == nil && overrides.count == 6 && overrides.last == 0)
    let trouble = TroubleState(cooling: gate.cooling, concealer: Concealer(), pending: []) { _ in
      "Editor"
    }
    #expect(
      AppTrouble.notices(access: .running, trouble: trouble).first?.hasPrefix(
        "Not responding: Editor") == true)
    #expect(answer(0) == .cannotComplete)
  }

  @Test func discoveryRetriesOneHangPerCooldownAndNeverAcceptsAPartialListing() {
    var now = 0.0
    let gate = OwnerGate(clock: { now }, started: { _ in 1 })
    let sweep = ObservationSweep(loop: CFRunLoopGetCurrent())
    var reads = 0
    func listing(_ result: AXError) -> [Int]? {
      gate.discover(
        1, started: 1, sweep: sweep, trusted: { true },
        {
          [1, 2, 3].filter { id in
            gate.askAX(1) {
              reads += 1
              return id == 2 ? result : .success
            } == .success
          }
        })
    }
    for attempt in 1...3 {
      #expect(listing(.cannotComplete) == nil)
      let retry = now + OwnerGate.cooldown
      now = retry - 0.001
      #expect(listing(.success) == nil && reads == 2 * attempt)
      now = retry
    }
    #expect(listing(.success) == [1, 2, 3] && reads == 9 && gate.cooling.isEmpty)
  }

  @Test(arguments: [AXError.success, .cannotComplete])
  func replacementDuringDiscoveryInheritsNeitherReplyNorCooldown(_ result: AXError) {
    var started = 1.0
    let gate = OwnerGate(clock: { 0 }, started: { _ in started })
    let sweep = ObservationSweep(loop: CFRunLoopGetCurrent())
    let stale = gate.discover(
      1, started: 1, sweep: sweep, trusted: { true },
      {
        gate.askAX(1) {
          started = 2
          return result
        }
      })
    #expect(stale == nil && gate.cooling.isEmpty)
    let replacement = gate.discover(
      1, started: 2, sweep: sweep, trusted: { true },
      {
        gate.askAX(1) { .success }
      })
    #expect(replacement == .success)
  }

  @Test func permissionLossInvalidatesDiscoveryEvenWhenTheLastReadSucceeded() {
    var trusted = true
    let gate = OwnerGate(clock: { 0 }, started: { _ in 1 })
    let sweep = ObservationSweep(loop: CFRunLoopGetCurrent())
    var reads = 0
    func list(_ result: AXError, revoke: Bool = false) -> Int? {
      gate.discover(
        1, started: 1, sweep: sweep, trusted: { trusted },
        {
          _ = gate.askAX(1, category: .list) {
            reads += 1
            if revoke { trusted = false }
            return result
          }
          return 42
        })
    }
    #expect(list(.apiDisabled) == nil)
    #expect(list(.success, revoke: true) == nil)
    #expect(list(.success) == nil && reads == 2)
    trusted = true
    #expect(list(.success) == 42 && reads == 3 && gate.cooling.isEmpty)
  }

  @Test func failedTimeoutSetupNeverFallsBackToAnUnboundedRead() {
    let gate = OwnerGate(clock: { 0 }, started: { _ in 1 })
    let sweep = ObservationSweep(loop: CFRunLoopGetCurrent())
    var reads = 0
    let value = gate.discover(
      1, started: 1, sweep: sweep, trusted: { true },
      {
        gate.askAX(1) {
          gate.withTimeout(set: { _ in .invalidUIElement }) {
            reads += 1
            return AXError.success
          } ?? .failure
        }
      })
    #expect(value == nil && reads == 0 && gate.cooling.isEmpty)
  }

  @Test func slowAnswerVoidsTheListingUntilOneHealthyProbe() throws {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var requests = 0
    func answer(_ duration: Double) -> Result<Int, FrameError> {
      gate.ask(1) {
        requests += 1
        now += duration
        return .success(42)
      }
    }
    let listing = gate.complete(1) { () -> Int? in
      #expect(answer(OwnerGate.slowAnswer - 0.001) == .success(42))
      #expect(answer(OwnerGate.slowAnswer + 0.001) == .failure(.unresponsive))
      return 42
    }
    #expect(listing == nil)
    let trouble = TroubleState(cooling: gate.cooling, concealer: Concealer(), pending: []) { _ in
      "Editor"
    }
    #expect(
      AppTrouble.notices(access: .running, trouble: trouble).first?.contains("Editor") == true)
    #expect(try gate.ask(2) { .success(7) }.get() == 7)
    let deadline = now + OwnerGate.cooldown
    now = deadline - 0.001
    #expect(answer(0) == .failure(.unresponsive))
    #expect(requests == 2)
    now = deadline
    #expect(answer(OwnerGate.slowAnswer) == .success(42))
    #expect(gate.cooling.isEmpty)
    #expect(answer(0) == .success(42))
  }

  @Test func logsOnlyCooldownStartsWithTheOriginalRequestOutcome() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var lines: [String] = []
    gate.logCooldown = { lines.append($0) }
    _ = gate.ask(8) {
      now += 0.251
      return .success("Private window title")
    }
    gate.send(8) { .cannotComplete }
    gate.send(9) { .failure }
    now += OwnerGate.cooldown
    gate.send(8) {
      now += 0.125
      return .cannotComplete
    }
    gate.send(9) {
      now += 0.375
      return .failure
    }
    #expect(
      lines == [
        "AX cooldown: pid 8, elapsed 251.000 ms, succeeded true",
        "AX cooldown: pid 8, elapsed 125.000 ms, succeeded false",
        "AX cooldown: pid 9, elapsed 375.000 ms, succeeded false",
      ])
  }

  @Test func systemCooldownStillAllowsConfirmedFrontmostFocus() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var reads: [Int32] = []
    func focus(_ window: Int32?) -> Result<Int32?, FrameError> {
      gate.focusedWindow(
        systemWide: Int32(0), frontmost: { .success(7) }, owner: { $0 },
        copy: { element, name in
          reads.append(element)
          if element == 0 {
            now += 0.251
            return (.success, 9)
          }
          if name == kAXFocusedWindowAttribute, let window { return (.success, window) }
          return (.noValue, nil)
        })
    }
    #expect(focus(10) == .success(10))
    #expect(gate.cooling == [0])
    #expect(focus(11) == .success(11))
    #expect(reads == [0, 7, 7])
    #expect(focus(nil) == .failure(.unresponsive))
    gate.send(7) { .cannotComplete }
    #expect(focus(12) == .failure(.unresponsive))
    #expect(reads == [0, 7, 7, 7, 7])
  }

  @Test(arguments: [0, 1, 2, 3])
  func frameMessagesAreTimedSeparatelyAndEnhancedUIIsRestored(slowStep: Int) {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var messages: [String] = []
    func message(_ name: String) -> AXError {
      messages.append(name)
      now += messages.count == slowStep ? 0.3 : 0.2
      return .success
    }
    let result = gate.withoutEnhancedUI(
      1, set: { message($0 ? "restore" : "disable") },
      write: { gate.send(1) { message("move") } })
    let expected = slowStep == 1 ? ["disable", "restore"] : ["disable", "move", "restore"]
    #expect(messages == expected)
    if slowStep == 0 {
      #expect(gate.cooling.isEmpty)
      if case .failure = result { Issue.record("Fast messages must not add up to a timeout") }
    } else {
      #expect(gate.cooling == [1])
      if case .success = result { Issue.record("A slow message must fail the operation") }
    }
  }

  @Test func registrationRetriesAfterTimeoutAndThenStops() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var notifications = AppNotifications()
    var requests: [String] = []
    func reconcile(_ answer: AXError) {
      notifications.register(1, gate: gate) { name in
        requests.append(name)
        return answer
      }
    }
    reconcile(.cannotComplete)
    #expect(requests.count == 1)
    now = OwnerGate.cooldown - 0.001
    reconcile(.success)
    #expect(requests.count == 1)
    now = OwnerGate.cooldown
    reconcile(.success)
    reconcile(.success)
    #expect(requests.count == 5)
    #expect(
      Set(requests.dropFirst()) == [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
        kAXApplicationHiddenNotification, kAXApplicationShownNotification,
      ])
  }

  @Test func onlyTransientRegistrationFailuresAreRetried() {
    let gate = OwnerGate(clock: { 0 })
    var notifications = AppNotifications()
    notifications.register(1, gate: gate) { name in
      switch name {
      case kAXWindowCreatedNotification: .notificationAlreadyRegistered
      case kAXFocusedWindowChangedNotification: .failure
      case kAXApplicationHiddenNotification: .notificationUnsupported
      default: .success
      }
    }
    var retried: [String] = []
    for _ in 0..<2 {
      notifications.register(1, gate: gate) { name in
        retried.append(name)
        return .success
      }
    }
    #expect(retried == [kAXFocusedWindowChangedNotification])
  }

  @Test func slowRegistrationRetriesEvenAfterALateSuccess() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var notifications = AppNotifications()
    var attempts: [String] = []
    notifications.register(1, gate: gate) { name in
      attempts.append(name)
      now += OwnerGate.slowAnswer + 0.001
      return .success
    }
    #expect(attempts == [kAXWindowCreatedNotification])
    now += OwnerGate.cooldown
    notifications.register(1, gate: gate) { name in
      attempts.append(name)
      return .notificationAlreadyRegistered
    }
    #expect(attempts.count == 5 && attempts[1] == kAXWindowCreatedNotification)
  }

  @Test func registrationAndDiscoveryShareOneHungProbePerCooldown() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var notifications = AppNotifications()
    var requests = 0
    for tick in 0...10 {
      now = Double(tick)
      notifications.register(1, gate: gate) { _ in
        requests += 1
        return .cannotComplete
      }
      gate.send(1) {
        requests += 1
        return .cannotComplete
      }
      #expect(requests == 1 + Int(now / OwnerGate.cooldown))
    }
  }

  @Test func coolingListsOnlyTimedOutOwnersAndEmptiesWhenTheCooldownEnds() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    _ = gate.ask(2) { Result<Void, FrameError>.success(()) }
    #expect(gate.cooling == [1])
    now += OwnerGate.cooldown
    #expect(gate.cooling.isEmpty)
  }

  @Test func replacementOrTerminationEndsCooldownDespiteAnUnreadableStart() {
    var start: Double? = 1000
    let gate = OwnerGate(clock: { 0 }, started: { _ in start })
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    start = nil
    #expect(gate.cooling == [1])
    start = 2000
    #expect(gate.cooling.isEmpty)

    start = nil
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    #expect(gate.cooling == [1])
    gate.forget(1)
    #expect(gate.cooling.isEmpty)
  }

  @Test func readingCoolingNeverAsksAnOwner() {
    let gate = OwnerGate(clock: { 0 })
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    var asked = false
    _ = gate.cooling
    _ = gate.ask(1) {
      asked = true
      return Result<Void, FrameError>.success(())
    }
    #expect(!asked)
  }
}
