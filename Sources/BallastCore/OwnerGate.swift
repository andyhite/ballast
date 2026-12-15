import CoreGraphics

/// Owner-level timeout handling shared by every Accessibility request: discovery, focus,
/// frames, hiding and recovery. One timeout puts the owning process in cooldown, during which
/// its requests are answered as unresponsive without asking it, so a hung app costs at most
/// one messaging timeout per cooldown however many windows or kinds of work ask for it, while
/// other owners carry on. The first request after the cooldown probes the owner; any answer
/// ends the cooldown. A process that replaced the stalled one (same pid, later start) starts
/// clean. Used only on the Accessibility worker.
public final class OwnerGate {
  /// Seconds an owner that timed out is skipped before the next probe.
  public static let cooldown: Double = 5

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

  /// Sends one request to `pid`'s owner unless it is cooling down. A timeout starts the
  /// cooldown; any other outcome is an answer and ends it.
  public func ask<T>(_ pid: Int32, _ request: () -> Result<T, FrameError>) -> Result<T, FrameError>
  {
    guard isAvailable(pid) else { return .failure(.unresponsive) }
    let result = request()
    if case .failure(.unresponsive) = result {
      stalled[pid] = (clock() + Self.cooldown, started(pid))
    } else {
      stalled[pid] = nil
    }
    return result
  }

  /// Runs `read`, a batch of requests to `pid`'s owner. Nil when the owner is cooling down or
  /// any request in the batch timed out or was skipped, so a partial answer is never taken
  /// for a complete one.
  public func complete<T>(_ pid: Int32, _ read: () -> T?) -> T? {
    guard isAvailable(pid) else { return nil }
    let value = read()
    return isAvailable(pid) ? value : nil
  }

  /// Drops what is known about `pid`, whose process ended.
  public func forget(_ pid: Int32) { stalled[pid] = nil }
}

/// A client whose every request goes through `gate`.
public struct GatedClient<Base: FrameClient>: FrameClient {
  public let base: Base
  public let gate: OwnerGate

  public init(_ base: Base, gate: OwnerGate) {
    self.base = base
    self.gate = gate
  }

  public func isAvailable(_ pid: Int32) -> Bool { gate.isAvailable(pid) }

  public func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    gate.ask(window.pid) { base.frame(of: window) }
  }

  public func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<
    Void, FrameError
  > {
    gate.ask(window.pid) { base.setFrame(target, current: current, of: window) }
  }
}

extension GatedClient: ConcealClient where Base: ConcealClient {
  public func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    gate.ask(window.pid) { base.isMinimized(window) }
  }

  public func unminimize(_ window: WindowID) -> Result<Void, FrameError> {
    gate.ask(window.pid) { base.unminimize(window) }
  }
}
