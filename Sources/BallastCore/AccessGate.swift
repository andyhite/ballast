/// Whether Ballast can manage windows with its current Accessibility permission.
public enum ManagerState: Equatable, Sendable {
  /// Not trusted and never started: show Grant, observe nothing.
  case needsPermission
  /// Trusted and observing windows.
  case running
  /// Trust was revoked while running. Observation resumes when trust returns.
  case suspended
}

/// The one place deciding when observation may run. Nothing here prompts: the system
/// permission prompt only follows an explicit Grant from the user.
public struct AccessGate: Equatable, Sendable {
  public private(set) var state: ManagerState = .needsPermission

  public init() {}

  public var isObserving: Bool { state == .running }

  /// Returns true only when observation needs to start or stop.
  public mutating func update(trusted: Bool) -> Bool {
    guard trusted != isObserving else { return false }
    state = trusted ? .running : .suspended
    return true
  }
}
