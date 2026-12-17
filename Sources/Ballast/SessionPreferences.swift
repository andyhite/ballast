import Foundation
import Observation

/// Device-local consent is independent of configuration imports and live-window recovery.
@MainActor @Observable
final class SessionPreferences {
  private enum Consent: String { case off, on, clearing, disabling }
  private static let key = "sessionRestoration"
  private let defaults: UserDefaults
  private let provision: () -> Bool
  private let resetKey: () -> Bool
  private var consent: Consent {
    didSet { defaults.set(consent.rawValue, forKey: Self.key) }
  }
  let store: SessionStore
  private var consentError: String?
  var error: String? {
    if let consentError { return consentError }
    switch store.problem {
    case .unreadable:
      return "Ballast couldn’t read the saved session on this Mac. New saves will replace it."
    case .newerVersion:
      return "A newer version of Ballast saved this session. Update Ballast to use it."
    case .keyUnavailable:
      return Self.keyError
    case .readFailed:
      return "Ballast couldn’t read the saved session. Use Clear Saved Session to start over."
    case .writeFailed:
      return "Ballast couldn’t save the session. Check available disk space "
        + "and folder permissions. Ballast will retry in an hour."
    case nil:
      return nil
    }
  }
  private static let keyError =
    "Ballast couldn’t access the session key in your login keychain. "
    + "Check keychain access or use Clear Saved Session to start over."
  private(set) var cleared = false
  var enabled: Bool { consent == .on || consent == .clearing }

  init(
    defaults: UserDefaults = .standard, store: SessionStore = SessionStore(),
    provision: @escaping () -> Bool = { SessionKeyStore().provision() != nil },
    resetKey: @escaping () -> Bool = { SessionKeyStore().reset() }
  ) {
    self.defaults = defaults
    self.store = store
    self.provision = provision
    self.resetKey = resetKey
    consent = defaults.string(forKey: Self.key).flatMap(Consent.init(rawValue:)) ?? .off
    switch consent {
    case .on:
      store.setEnabled(true, keyAvailable: provision())
    case .off: break
    case .clearing, .disabling: clear()
    }
  }

  func setEnabled(_ on: Bool) {
    guard on != enabled else { return }
    cleared = false
    // Fresh consent must not adopt a leftover snapshot from a lost preference.
    guard erase(keepingEnabled: false), on else { return }
    guard provision() else {
      consentError = "Couldn’t create a session key. Check access to your login keychain."
      return
    }
    consent = .on
    store.setEnabled(true)
  }

  func clear() {
    cleared = erase(keepingEnabled: enabled)
  }

  private func erase(keepingEnabled: Bool) -> Bool {
    // Remember an interrupted or refused deletion before any future launch can read hints.
    consent = keepingEnabled ? .clearing : .disabling
    guard store.setEnabled(false) else {
      consentError =
        "Couldn’t delete the saved session. Saving and matching are paused. "
        + "Try Clear Saved Session again."
      return false
    }
    guard resetKey() else {
      consentError = "Couldn’t delete the session key. Check keychain access and try again."
      return false
    }
    guard !keepingEnabled || provision() else {
      consentError =
        "Session cleared, but Ballast couldn’t create a new key. "
        + "Check keychain access and try Clear Saved Session again."
      return false
    }
    consentError = nil
    consent = keepingEnabled ? .on : .off
    if keepingEnabled { store.setEnabled(true) }
    return true
  }
}
