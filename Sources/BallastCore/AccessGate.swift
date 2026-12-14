/// Whether Ballast may observe windows, from Accessibility trust and the user's Start.
public enum ManagerState: Equatable, Sendable {
  /// Not trusted and never started: show Grant, observe nothing.
  case needsPermission
  /// Trusted; waiting for the user to press Start.
  case ready
  /// Trusted and started: observing windows.
  case running
  /// Trust was revoked while running: observation stopped until trust returns and Start is pressed.
  case suspended
  /// The user paused: hidden windows were shown and observation stopped until Resume.
  case paused
}

/// The one place deciding when observation may run. Nothing here prompts: the system
/// permission prompt only follows an explicit Grant from the user.
public struct AccessGate: Equatable, Sendable {
  public private(set) var state: ManagerState = .needsPermission

  public init() {}

  public var isObserving: Bool { state == .running }

  /// Feeds the current trust status (polled without prompting).
  public mutating func update(trusted: Bool) {
    switch (state, trusted) {
    case (.needsPermission, true), (.suspended, true): state = .ready
    case (.ready, false), (.paused, false): state = .needsPermission
    case (.running, false): state = .suspended
    default: break
    }
  }

  /// The user pressed Start or Resume. Returns whether observation begins.
  @discardableResult
  public mutating func start() -> Bool {
    guard state == .ready || state == .paused else { return false }
    state = .running
    return true
  }

  /// The user pressed Pause. Returns whether observation stops.
  @discardableResult
  public mutating func pause() -> Bool {
    guard state == .running else { return false }
    state = .paused
    return true
  }
}
