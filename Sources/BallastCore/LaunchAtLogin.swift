/// The login item's registration as macOS reports it.
public enum LoginItemStatus: Equatable, Sendable {
  case notRegistered
  case enabled
  /// Registered, but the user must allow it in System Settings → General → Login Items.
  case requiresApproval
  /// macOS can't find the app to register, e.g. a build run outside an app bundle.
  case notFound
}

/// The macOS login item service, isolated so tests never touch real login items.
public protocol LoginItemService {
  var status: LoginItemStatus { get }
  func register() throws
  func unregister() throws
}

/// Launch at Login as Settings shows it. Registers only when the user turns it on, and always
/// shows what macOS reports rather than what was last requested.
public struct LaunchAtLogin {
  private let service: any LoginItemService
  public private(set) var status: LoginItemStatus
  /// Why the last change failed, if it did.
  public private(set) var error: String?

  public init(service: any LoginItemService) {
    self.service = service
    status = service.status
  }

  /// On while registered, including while macOS waits for approval, so the user can turn it off.
  public var isOn: Bool { status == .enabled || status == .requiresApproval }

  /// Picks up changes made in System Settings.
  public mutating func refresh() { status = service.status }

  public mutating func set(_ on: Bool) {
    do {
      if on { try service.register() } else { try service.unregister() }
      error = nil
    } catch let failure {
      error = "Couldn’t turn \(on ? "on" : "off") Launch at Login: \(failure.localizedDescription)"
    }
    refresh()
  }
}
