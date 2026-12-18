import ApplicationServices
import Foundation
import os

private let cooldownLog = Logger(subsystem: AppIdentity.bundleIdentifier, category: "windows")

extension FrameError {
  package init(_ error: AXError) { self = error == .cannotComplete ? .unresponsive : .rejected }
}

/// Shared by discovery, focus, frames, hiding and recovery on the Accessibility worker.
/// One slow or timed-out request puts that owner in cooldown. The first request after
/// cooldown probes it again. A replacement process starts clean.
public final class OwnerGate {
  /// Seconds an owner that timed out is skipped before the next probe.
  public static let cooldown: Double = 5
  /// Per message, not per window or batch.
  package static let slowAnswer: Double = 0.25
  package static let discoveryTimeout = 0.075

  /// Confined to a synchronous listing. A focus-driven listing keeps the normal timeout.
  private struct Probe {
    let pid: Int32
    let started: Double
    let sweep: ObservationSweep?
    var deadline: Double?
    var failed = false
  }

  private var probe: Probe?

  private let clock: () -> Double
  private let started: (Int32) -> Double?
  package var logCooldown: (String) -> Void = { cooldownLog.notice("\($0, privacy: .public)") }
  /// Owners cooling down: when the next probe is allowed and the process that timed out.
  private var stalled: [Int32: (until: Double, started: Double?)] = [:]

  /// - Parameters:
  ///   - clock: monotonic seconds.
  ///   - started: when a pid's current process started, `nil` if absent or unreadable.
  public init(clock: @escaping () -> Double, started: @escaping (Int32) -> Double? = { _ in nil }) {
    self.clock = clock
    self.started = started
  }

  /// False while `pid`'s owner is cooling down.
  public func isAvailable(_ pid: Int32) -> Bool {
    guard let entry = stalled[pid] else { return true }
    if clock() < entry.until {
      // Only two known starts can prove the stalled process was replaced.
      guard let original = entry.started, let current = started(pid), current != original else {
        return false
      }
    }
    stalled[pid] = nil
    return true
  }

  /// Owners cooling down now. Reads only: no owner is asked.
  public var cooling: [Int32] { Array(stalled.keys).filter { !isAvailable($0) } }

  package func discover<T>(
    _ pid: Int32, started expected: Double, sweep: ObservationSweep?, trusted: () -> Bool,
    _ read: () -> T?
  ) -> T? {
    guard isAvailable(pid), started(pid) == expected, trusted() else { return nil }
    probe = Probe(pid: pid, started: expected, sweep: sweep)
    defer { probe = nil }
    guard let value = read(), probe?.failed == false, started(pid) == expected, trusted() else {
      return nil
    }
    return value
  }

  /// AX timeouts belong to the exact receiver, not even to equal elements. Zero returns it
  /// to the process default before any retained element can be used for a command.
  package func withTimeout<T>(set: (Float) -> AXError, _ request: () -> T?) -> T? {
    guard let probe, probe.sweep != nil else { return request() }
    guard !probe.failed else { return nil }
    let seconds = probe.deadline.map { $0 - clock() } ?? Self.discoveryTimeout
    // A sub-millisecond remainder could round down to zero (the process default).
    guard seconds >= 0.001, set(Float(seconds)) == .success else {
      self.probe?.failed = true
      return nil
    }
    let value = request()
    guard set(0) == .success else {
      self.probe?.failed = true
      return nil
    }
    return value
  }

  /// A late answer voids the batch just like a messaging timeout.
  public func ask<T>(_ pid: Int32, _ request: () -> Result<T, FrameError>) -> Result<T, FrameError>
  {
    ask(pid, category: .read, request)
  }

  package func ask<T>(
    _ pid: Int32, category: InteractionTrace.Request, _ request: () -> Result<T, FrameError>
  ) -> Result<T, FrameError> {
    timed(pid, category, request) { result in
      if case .failure(let error) = result { return error }
      return nil
    } ?? .failure(.unresponsive)
  }

  /// Time the raw reply before callers interpret refusals as empty values or verify by readback.
  package func askAX(
    _ pid: Int32, category: InteractionTrace.Request = .read, _ request: () -> AXError
  ) -> AXError {
    timed(pid, category, request) { error in
      if error == .apiDisabled { probe?.failed = true }
      return error == .success ? nil : FrameError(error)
    } ?? .cannotComplete
  }

  private func timed<T>(
    _ pid: Int32, _ category: InteractionTrace.Request, _ request: () -> T,
    failure: (T) -> FrameError?
  ) -> T? {
    if let probe, probe.failed || probe.pid != pid {
      self.probe?.failed = true
      return nil
    }
    guard isAvailable(pid) else { return nil }
    if let trace = InteractionTrace.current {
      trace.request(category)
      if category == .frameWrite || category == .action { trace.feedback() }
    }
    let start = clock()
    let result = request()
    let end = clock()
    let elapsed = end - start
    let error = failure(result)
    if let sweep = probe?.sweep {
      // A long idle list of fast replies isn't a hang. Once input queues, share one
      // budget starting with the in-progress message, not a fresh timeout per child.
      if probe?.deadline == nil, sweep.hasPending {
        probe?.deadline = start + Self.discoveryTimeout
      }
      if let deadline = probe?.deadline, end > deadline { probe?.failed = true }
    }
    let limit = probe?.sweep == nil ? Self.slowAnswer : Self.discoveryTimeout
    if elapsed <= limit && error != .unresponsive { return result }
    probe?.failed = true
    stalled[pid] = (end + Self.cooldown, probe?.started ?? started(pid))
    let milliseconds = String(format: "%.3f", elapsed * 1000)
    logCooldown("AX cooldown: pid \(pid), elapsed \(milliseconds) ms, succeeded \(error == nil)")
    return nil
  }

  /// Runs `read`, a batch of requests to `pid`'s owner. Nil when the owner is cooling down or
  /// any request in the batch was slow, timed out or was skipped, so a partial answer is never taken
  /// for a complete one.
  public func complete<T>(_ pid: Int32, _ read: () -> T?) -> T? {
    guard isAvailable(pid) else { return nil }
    let value = read()
    return isAvailable(pid) ? value : nil
  }

  /// Drops what is known about `pid`, whose process ended.
  public func forget(_ pid: Int32) { stalled[pid] = nil }

  /// Only an explicit empty answer means focus was lost. An unsupported attribute may
  /// belong to a panel that still has keyboard focus.
  package func focusedWindow<Element>(
    systemWide: Element, frontmost: () -> Result<Element?, FrameError>,
    owner: (Element) -> Int32, copy: (Element, String) -> (AXError, Element?)
  ) -> Result<Element?, FrameError> {
    func read(_ element: Element, _ name: String) -> Result<Element?, FrameError> {
      var value: Element?
      let error = askAX(owner(element)) {
        let (status, answer) = copy(element, name)
        value = answer
        return status
      }
      switch error {
      case .success where value != nil: return .success(value)
      case .noValue: return .success(nil)
      default: return .failure(FrameError(error))
      }
    }

    func focused(in app: Element?) -> Result<Element?, FrameError> {
      guard let app else { return .success(nil) }
      let direct = read(app, kAXFocusedWindowAttribute)
      if case .success(_?) = direct { return direct }

      // Some apps expose the window only through its focused descendant.
      let descendant: Result<Element?, FrameError> = read(app, kAXFocusedUIElementAttribute)
        .flatMap { element in
          guard let element else { return .success(nil) }
          return read(element, kAXWindowAttribute)
        }
      if case .success(_?) = descendant { return descendant }
      if case .failure = direct { return direct }
      return descendant
    }

    switch read(systemWide, kAXFocusedApplicationAttribute) {
    case .success(let app?): return focused(in: app)
    case .success(nil): return frontmost().flatMap(focused)
    case .failure(.unresponsive):
      // A positive app answer can recover focus. A missing one cannot prove focus was lost.
      let fallback = frontmost().flatMap(focused)
      if case .success(nil) = fallback { return .failure(.unresponsive) }
      return fallback
    case .failure(let error): return .failure(error)
    }
  }

  /// For writes verified by readback and notifications with their own result handling.
  @discardableResult
  package func send(
    _ pid: Int32, category: InteractionTrace.Request = .write, _ request: () -> AXError
  ) -> Result<Void, FrameError> {
    askAX(pid, category: category, request) == .cannotComplete
      ? .failure(.unresponsive) : .success(())
  }

  /// Assistive technology needs Enhanced UI restored even if disabling it or moving
  /// the window timed out. Only that paired restore may bypass a new cooldown.
  package func withoutEnhancedUI(
    _ pid: Int32, set: (Bool) -> AXError, write: () -> Result<Void, FrameError>
  ) -> Result<Void, FrameError> {
    guard isAvailable(pid) else { return .failure(.unresponsive) }
    let result = send(pid) { set(false) }.flatMap { write() }
    if case .failure(.unresponsive) = result {
      InteractionTrace.current?.request(.write)
      _ = set(true)
      return result
    }
    return send(pid) { set(true) }.flatMap { result }
  }
}

/// Registration belongs to the observer, not to a particular window listing.
package struct AppNotifications {
  private var pending = [
    kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
    kAXApplicationHiddenNotification, kAXApplicationShownNotification,
  ]

  package init() {}

  package var needsRetry: Bool { !pending.isEmpty }

  package mutating func register(_ pid: Int32, gate: OwnerGate, add: (String) -> AXError) {
    pending.removeAll { name in
      let result = gate.askAX(pid, category: .notification) { add(name) }
      return result == .success || result == .notificationAlreadyRegistered
        || result == .notificationUnsupported
    }
  }
}
