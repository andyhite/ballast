import ApplicationServices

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

  private let clock: () -> Double
  private let started: (Int32) -> Double?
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

  /// A late answer voids the batch just like a messaging timeout.
  public func ask<T>(_ pid: Int32, _ request: () -> Result<T, FrameError>) -> Result<T, FrameError>
  {
    guard isAvailable(pid) else { return .failure(.unresponsive) }
    let start = clock()
    let result = request()
    let end = clock()
    if end - start <= Self.slowAnswer {
      switch result {
      case .failure(.unresponsive): break
      default: return result
      }
    }
    stalled[pid] = (end + Self.cooldown, started(pid))
    return .failure(.unresponsive)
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
      ask(owner(element)) {
        switch copy(element, name) {
        case (.success, let value?): return .success(value)
        case (.noValue, _): return .success(nil)
        case (let error, _): return .failure(FrameError(error))
        }
      }
    }

    let application: Result<Element?, FrameError> = read(systemWide, kAXFocusedApplicationAttribute)
      .flatMap { app in
        if let app { return .success(app) }
        return frontmost()
      }
    return application.flatMap { app in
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
  }

  /// For writes verified by readback and notifications with their own result handling.
  @discardableResult
  package func send(_ pid: Int32, _ request: () -> AXError) -> Result<Void, FrameError> {
    ask(pid) { request() == .cannotComplete ? .failure(.unresponsive) : .success(()) }
  }

  /// Assistive technology needs Enhanced UI restored even if disabling it or moving
  /// the window timed out. Only that paired restore may bypass a new cooldown.
  package func withoutEnhancedUI(
    _ pid: Int32, set: (Bool) -> AXError, write: () -> Result<Void, FrameError>
  ) -> Result<Void, FrameError> {
    guard isAvailable(pid) else { return .failure(.unresponsive) }
    let result = send(pid) { set(false) }.flatMap { write() }
    if case .failure(.unresponsive) = result {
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

  package mutating func register(_ pid: Int32, gate: OwnerGate, add: (String) -> AXError) {
    pending.removeAll { name in
      let answer: Result<AXError, FrameError> = gate.ask(pid) {
        let result = add(name)
        return result == .cannotComplete ? .failure(.unresponsive) : .success(result)
      }
      guard case .success(let result) = answer else { return false }
      return result == .success || result == .notificationAlreadyRegistered
        || result == .notificationUnsupported
    }
  }
}
