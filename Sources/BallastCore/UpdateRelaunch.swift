/// Ballast's side of an update that replaces the app and relaunches it. Before the installer
/// takes over, Ballast shows every window it hid and stops managing, as quitting does. The
/// update goes ahead only when nothing it hid is left hidden; otherwise it waits, management
/// resumes from the saved recovery state and the menu says how to try again.
public struct UpdateRelaunch: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case idle
    /// Showing windows; `cancelled` once the update was called off meanwhile.
    case restoring(cancelled: Bool)
    /// Every window is back and the installer was told to go ahead.
    case installing
    /// The update waits for the user to try again; the text says why and how.
    case deferred(String)
  }

  /// What showing every window before the update left.
  public enum Restoration: Equatable, Sendable {
    /// Nothing Ballast hid is still hidden.
    case shown
    /// These windows are still hidden; their recovery records are kept.
    case hidden([String])
    /// Ballast has no Accessibility access, so it cannot show the windows it hid.
    case noAccess
    /// Ballast is not managing windows, for this reason, and hid windows it cannot show now.
    case held(String)
  }

  public enum Step: Equatable, Sendable {
    /// Show every window, stop managing, then report `restored`.
    case restore
    /// Nothing to do now.
    case wait
    /// Let the installer replace Ballast and relaunch it.
    case install
    /// Start managing again; nothing installs now.
    case resume
  }

  public private(set) var phase: Phase = .idle

  public init() {}

  /// Why the update waits, for the menu.
  public var deferral: String? {
    if case .deferred(let why) = phase { why } else { nil }
  }

  /// The update is ready to install and relaunch, or the user tries again after a deferral.
  public mutating func requested() -> Step {
    switch phase {
    case .idle, .deferred:
      phase = .restoring(cancelled: false)
      return .restore
    case .restoring, .installing:
      return .wait
    }
  }

  /// The restoration `requested` asked for finished.
  public mutating func restored(_ restoration: Restoration) -> Step {
    guard case .restoring(let cancelled) = phase else { return .wait }
    if cancelled {
      phase = .idle
      return .resume
    }
    let why: String
    switch restoration {
    case .shown:
      phase = .installing
      return .install
    case .hidden(let windows):
      why =
        "Ballast couldn't show \(windows.joined(separator: ", ")); their recovery records are "
        + "kept. Choose Retry Restore when available, then Install Update. "
        + "Quitting now installs the update without reopening Ballast."
    case .noAccess:
      why =
        "Ballast needs Accessibility access to show the windows it hid. Turn it back on, then "
        + "choose Install Update."
    case .held(let reason):
      why =
        "Ballast is not managing windows (\(reason)) and still has windows hidden. Choose "
        + "Restore Hidden Windows, then Install Update."
    }
    phase = .deferred("Update not installed yet: " + why)
    return .resume
  }

  /// The update was called off: the user cancelled it or it failed. Returns `resume` when
  /// management stopped for it and nothing will start it again otherwise.
  public mutating func cancelled() -> Step {
    switch phase {
    case .restoring:
      phase = .restoring(cancelled: true)
      return .wait
    case .installing:
      phase = .idle
      return .resume
    case .idle, .deferred:
      phase = .idle
      return .wait
    }
  }

  /// An unmanaged session cannot show windows. Wait for unreadable records or any hide
  /// that might still be live, without changing the saved session.
  public static func unmanaged(
    access: Bool, held: String?, recorded: RecoveryState?,
    started: (Int32) -> Double? = { _ in nil }, alive: Set<WindowID>? = nil
  ) -> Restoration {
    if let recorded,
      recorded.hidden.allSatisfy({ $0.window.isClosed(started: started, alive: alive) })
    {
      return .shown
    }
    if !access { return .noAccess }
    return .held(held ?? "the recovery state cannot be read")
  }
}

extension Recovery {
  /// Before an update replaces Ballast: shows every window as quitting does (`revealAll`)
  /// and returns the windows still hidden that hold the update back, sorted. One Ballast
  /// minimized in an app the user hid stays minimized and does not hold it back: the Dock
  /// reaches it, and its record carries to the relaunched session like every other.
  public mutating func revealForUpdate(
    live: (WindowKey) -> Bool, now: Double, concealer: inout Concealer,
    unminimizable: (WindowID) -> Bool, screens: [ScreenArea], client: some ConcealClient
  ) -> [WindowID] {
    let kept = revealAll(
      live: live, now: now, concealer: &concealer, unminimizable: unminimizable,
      screens: screens, client: client)
    return kept.filter { concealer.concealed[$0]?.method != .minimized || unminimizable($0) }
  }
}
