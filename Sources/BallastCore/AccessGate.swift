import Foundation

/// Whether Ballast can manage windows with its current Accessibility permission.
public enum ManagerState: Equatable, Sendable {
  /// Not trusted and never started: show Grant, observe nothing.
  case needsPermission
  /// Trusted and observing windows.
  case running
  /// Trust was revoked while running. Observation resumes when trust returns.
  case suspended
}

/// How a Grant reaches macOS.
public enum GrantRoute: Equatable, Sendable {
  /// The system's own Accessibility prompt.
  case systemPrompt
  /// Privacy & Security > Accessibility in System Settings.
  case systemSettings
}

/// What the guide and menu say about Accessibility in one permission state.
public struct AccessGuidance: Equatable, Sendable {
  public let title: String
  public let text: String
  /// The Grant button's title; nil once permission is on.
  public let action: String?

  public static let screenRecording =
    "Screen Recording is optional. Ballast uses it only for window snapshots. "
    + "Snapshots are off unless you turn them on in Settings."
}

/// The one place deciding when observation may run. Nothing here prompts: the system
/// permission prompt only follows an explicit Grant from the user.
public struct AccessGate: Equatable, Sendable {
  public private(set) var state: ManagerState = .needsPermission
  /// Whether this launch already asked macOS for its prompt.
  public private(set) var prompted = false

  public init() {}

  public var isObserving: Bool { state == .running }

  /// Returns true only when observation needs to start or stop.
  public mutating func update(trusted: Bool) -> Bool {
    guard trusted != isObserving else { return false }
    state = trusted ? .running : .suspended
    return true
  }

  /// Where the user's Grant goes, or nil when permission is already on. Only the first Grant
  /// of a launch that was never trusted asks for the system prompt; every later one, and any
  /// after revocation, opens System Settings, so the prompt never repeats.
  public mutating func grant() -> GrantRoute? {
    switch state {
    case .running: return nil
    case .suspended: return .systemSettings
    case .needsPermission:
      if prompted { return .systemSettings }
      prompted = true
      return .systemPrompt
    }
  }

  public var guidance: AccessGuidance {
    let why =
      "Ballast tiles windows by moving and resizing other apps’ windows. macOS allows that only "
      + "with Accessibility permission, and Ballast uses it only to find and arrange windows."
    let settings = "Open System Settings…"
    switch state {
    case .running:
      return AccessGuidance(
        title: "Ballast can arrange your windows",
        text: "Accessibility is on. If you turn it off later, Ballast stops moving windows "
          + "and picks up where it left off when you turn it back on.",
        action: nil)
    case .needsPermission where !prompted:
      return AccessGuidance(
        title: "Allow Ballast to arrange windows", text: why, action: "Grant Accessibility…")
    case .needsPermission:
      return AccessGuidance(
        title: "Turn on Ballast in System Settings",
        text: why + " In Privacy & Security > Accessibility, turn on Ballast. It starts by "
          + "itself once it’s on; there is no need to reopen it.",
        action: settings)
    case .suspended:
      return AccessGuidance(
        title: "Accessibility was turned off",
        text: "Ballast stopped moving windows and left them where they are; windows on other "
          + "Spaces stay hidden. Turn Ballast back on in Privacy & Security > Accessibility "
          + "and it resumes by itself, putting each window back in its Space. If one still "
          + "seems missing, quit and reopen Ballast.",
        action: settings)
    }
  }
}

/// When to read Accessibility trust again.
package enum TrustWatch {
  /// Posted when the Accessibility list changes. Undocumented, hence the fallback timer.
  package static let listChanged = Notification.Name("com.apple.accessibility.api")
  /// The list can change before the trust answer does; read once more after this.
  package static let settle: TimeInterval = 1
  package static let fallback: TimeInterval = 10

  @discardableResult
  package static func scheduleFallback(_ check: @escaping @Sendable () -> Void) -> CFRunLoopTimer {
    let timer = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + fallback, fallback, 0, 0
    ) { _ in check() }!
    CFRunLoopTimerSetTolerance(timer, fallback / 10)
    // Keep checking even while a menu is tracking and the default mode is idle.
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .commonModes)
    return timer
  }
}
