import BallastCore
import CryptoKit
import Foundation
import IOKit
import Security

/// The session key: 32 random bytes in the login keychain, then HKDF-bound to this Mac's
/// hardware UUID, so a copied keychain item yields a different key on another host.
/// Any denial, malformed item or host failure returns nil; nothing falls back or is logged.
struct SessionKeyStore {
  /// Low-level seams; the defaults touch the real keychain, host and RNG.
  struct Operations {
    var read: () -> (status: OSStatus, data: Data?)
    var add: (Data) -> OSStatus
    var delete: () -> OSStatus
    var random: (Int) -> Data?
    var hostID: () -> String?

    static func live() -> Operations {
      Operations(
        read: {
          var item: CFTypeRef?
          let status = withoutUI {
            SecItemCopyMatching(query(adding: [kSecReturnData: true]) as CFDictionary, &item)
          }
          return (status, item as? Data)
        },
        add: { data in
          withoutUI { SecItemAdd(query(adding: [kSecValueData: data]) as CFDictionary, nil) }
        },
        delete: { withoutUI { SecItemDelete(query(adding: [:]) as CFDictionary) } },
        random: { count in
          var data = Data(count: count)
          let status = data.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!)
          }
          return status == errSecSuccess ? data : nil
        },
        hostID: {
          let entry = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
          guard entry != 0 else { return nil }
          defer { IOObjectRelease(entry) }
          return IORegistryEntryCreateCFProperty(
            entry, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        })
    }
  }

  private static let service = AppIdentity.bundleIdentifier + ".session-key"
  private static let interactionLock = NSLock()
  private static let secretSize = 32

  private let ops: Operations

  init(_ ops: Operations = .live()) { self.ops = ops }

  /// The app has no provisioning profile for the data-protection keychain. LAContext
  /// cannot suppress legacy keychain prompts, so scope the legacy switch to one call. The
  /// legacy switch has no replacement, so its deprecation is silenced here only.
  @diagnose(DeprecatedDeclaration, as: ignored)
  private static func withoutUI(_ operation: () -> OSStatus) -> OSStatus {
    interactionLock.withLock {
      var allowed: DarwinBoolean = false
      guard SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess,
        SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
      else { return errSecInteractionNotAllowed }
      defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
      return operation()
    }
  }

  static func query(adding extra: [CFString: Any]) -> [CFString: Any] {
    return [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: "session",
      kSecAttrSynchronizable: false,
      kSecUseDataProtectionKeychain: false,
    ].merging(extra) { $1 }
  }

  /// Read-only: nil when missing, denied, malformed, or the host cannot be identified.
  func load() -> SymmetricKey? {
    let result = ops.read()
    guard result.status == errSecSuccess else { return nil }
    return derive(result.data)
  }

  /// Existing key, or a fresh one stored only when the item is definitively missing.
  func provision() -> SymmetricKey? {
    let result = ops.read()
    switch result.status {
    case errSecSuccess:
      return derive(result.data)
    case errSecItemNotFound:
      guard let secret = ops.random(Self.secretSize), secret.count == Self.secretSize else {
        return nil
      }
      switch ops.add(secret) {
      case errSecSuccess: return derive(secret)
      case errSecDuplicateItem: return load()  // lost a creation race
      default: return nil
      }
    default:
      return nil
    }
  }

  /// Deletes only this item; an already-missing item counts as success.
  func reset() -> Bool {
    let status = ops.delete()
    return status == errSecSuccess || status == errSecItemNotFound
  }

  private func derive(_ secret: Data?) -> SymmetricKey? {
    guard let secret, secret.count == Self.secretSize,
      let host = ops.hostID(), !host.isEmpty
    else { return nil }
    return HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: secret), salt: Data(host.utf8),
      info: Data(Self.service.utf8), outputByteCount: Self.secretSize)
  }
}
