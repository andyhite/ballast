import Foundation
import Sparkle

/// Where the last update check left things, as the menu and Settings show it.
public enum UpdateStatus: Equatable, Sendable {
  case idle
  case checking
  case upToDate
  case available(version: String)
  /// The feed or the update could not be reached.
  case offline
  /// The feed or the update failed signature or bundle checks; nothing was installed.
  case unverified
  case failed(String)

  public var message: String? {
    switch self {
    case .idle: nil
    case .checking: "Checking for updates…"
    case .upToDate: "Ballast is up to date"
    case .available(let version): "Ballast \(version) is available"
    case .offline: "Couldn’t check for updates: you’re offline"
    case .unverified:
      "Signature check failed. Nothing was installed. "
        + "Download Ballast at github.com/andyhite/ballast/releases/latest"
    case .failed(let why): "Update failed: \(why)"
    }
  }

  public var symbol: String {
    switch self {
    case .idle, .checking: "arrow.triangle.2.circlepath"
    case .upToDate: "checkmark.circle"
    case .available: "arrow.down.circle"
    case .offline: "wifi.slash"
    case .unverified: "xmark.shield"
    case .failed: "exclamationmark.triangle"
    }
  }

  /// How a finished update cycle reads. `found` is the version the cycle offered, if any.
  static func ended(error: NSError?, found: String?) -> UpdateStatus {
    let offered = found.map { UpdateStatus.available(version: $0) }
    guard let error else { return offered ?? .upToDate }
    if error.domain == SUSparkleErrorDomain, let raw = OSStatus(exactly: error.code),
      let code = SUError(rawValue: raw)
    {
      switch code {
      case .noUpdateError: return .upToDate
      case .installationCanceledError, .installationAuthorizeLaterError: return offered ?? .idle
      case .appcastParseError, .signatureError, .validationError, .insufficientSigningError,
        .notValidUpdateError:
        return .unverified
      default: break
      }
    }
    return isOffline(error) ? .offline : .failed(error.localizedDescription)
  }

  private static let offlineCodes: Set<Int> = [
    NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
    NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorDNSLookupFailed,
    NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed,
  ]

  /// Sparkle wraps the network failure; look through its underlying errors.
  private static func isOffline(_ error: NSError) -> Bool {
    var next: NSError? = error
    while let current = next {
      if current.domain == NSURLErrorDomain, offlineCodes.contains(current.code) { return true }
      next = current.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
  }
}

/// Ballast's updater: manual checks, the automatic-check preference and the status of the last
/// check. Sparkle keeps the preference in Ballast's user defaults; it is off until the user turns
/// it on (Info.plist `SUEnableAutomaticChecks`). Nothing installs without the user's choice, and
/// a relaunch waits for `onRelaunch` to let it go ahead.
@MainActor @Observable
public final class Updates: NSObject {
  public private(set) var status: UpdateStatus = .idle
  public private(set) var automaticallyChecks = false
  /// False when the updater could not start, e.g. a build without an update key.
  public private(set) var started = false
  /// Sparkle is ready to replace and relaunch Ballast; calling the closure lets it go ahead.
  @ObservationIgnored public var onRelaunch: ((@escaping () -> Void) -> Void)?
  /// Every update cycle that ends without replacing Ballast: up to date, failed or cancelled.
  @ObservationIgnored public var onCycleEnded: () -> Void = {}
  @ObservationIgnored private(set) var updater: SPUUpdater!
  @ObservationIgnored private let feed: URL?
  /// The version the current cycle offered.
  @ObservationIgnored private var found: String?

  /// `userDriver` replaces Sparkle's standard windows and `feed` the Info.plist feed, for tests.
  public init(hostBundle: Bundle = .main, userDriver: (any SPUUserDriver)? = nil, feed: URL? = nil)
  {
    self.feed = feed
    super.init()
    let driver = userDriver ?? SPUStandardUserDriver(hostBundle: hostBundle, delegate: self)
    updater = SPUUpdater(
      hostBundle: hostBundle, applicationBundle: hostBundle, userDriver: driver, delegate: self)
    automaticallyChecks = updater.automaticallyChecksForUpdates
  }

  public func start() {
    do {
      try updater.start()
      started = true
    } catch {
      status = .failed("Updates are unavailable: \(error.localizedDescription)")
    }
  }

  public func setAutomaticallyChecks(_ on: Bool) {
    updater.automaticallyChecksForUpdates = on
    automaticallyChecks = updater.automaticallyChecksForUpdates
  }

  /// Off while a check runs, so a second request can't start another.
  public var canCheck: Bool { started && status != .checking }

  /// Checks now, whatever the automatic preference. With an update already offered, Sparkle
  /// brings it forward instead of checking again.
  public func check() {
    guard canCheck else { return }
    if found == nil {
      status = .checking
      // Join the running check; Sparkle won't start another until it finishes.
      if updater.sessionInProgress { return }
    }
    updater.checkForUpdates()
  }
}

extension Updates: SPUUpdaterDelegate {
  public func feedURLString(for updater: SPUUpdater) -> String? { feed?.absoluteString }

  public func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    found = item.displayVersionString
    status = .available(version: item.displayVersionString)
  }

  public func updater(
    _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
    untilInvokingBlock installHandler: @escaping () -> Void
  ) -> Bool {
    guard let onRelaunch else { return false }
    onRelaunch(installHandler)
    return true
  }

  public func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?
  ) {
    let result = UpdateStatus.ended(error: error as NSError?, found: found)
    // Sparkle reports a successful check with no newer version as a no-update error.
    if updateCheck != .updatesInBackground || status == .checking || found != nil
      || result == .upToDate || result == .unverified
    {
      status = result
    }
    found = nil
    onCycleEnded()
  }
}

extension Updates: @preconcurrency SPUStandardUserDriverDelegate {
  public var supportsGentleScheduledUpdateReminders: Bool { true }

  /// An update an automatic check finds waits in the menu instead of opening a window over the
  /// tiled windows; `check` brings it forward.
  public func standardUserDriverShouldHandleShowingScheduledUpdate(
    _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
  ) -> Bool { false }
}
