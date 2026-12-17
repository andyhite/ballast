import BallastCore
import CryptoKit
import Foundation
import Security
import Testing

@testable import Ballast

@Suite struct SessionKeyStoreTests {
  /// In-memory keychain double recording what the store asked for.
  final class Fake {
    var item: Data?
    var readStatus: OSStatus?
    var addStatus: OSStatus = errSecSuccess
    var host: String? = "synthetic-host-a"
    var randomData: Data? = Data(repeating: 7, count: 32)
    var adds = 0
    var reads = 0
    var deletes = 0
    var deleteStatus: OSStatus?

    var store: SessionKeyStore {
      SessionKeyStore(
        .init(
          read: { [self] in
            reads += 1
            if let readStatus { return (readStatus, nil) }
            return item.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
          },
          add: { [self] data in
            adds += 1
            if addStatus == errSecSuccess { item = data }
            return addStatus
          },
          delete: { [self] in
            deletes += 1
            if let deleteStatus { return deleteStatus }
            guard item != nil else { return errSecItemNotFound }
            item = nil
            readStatus = nil
            return errSecSuccess
          },
          random: { [self] _ in randomData },
          hostID: { [self] in host }))
    }
  }

  private func bytes(_ key: SymmetricKey?) -> Data? { key.map { $0.withUnsafeBytes { Data($0) } } }

  @Test func queryIsLocalNonSyncedAndScopedToSession() {
    let q = SessionKeyStore.query(adding: [:])
    #expect(q[kSecAttrSynchronizable] as? Bool == false)
    #expect(q[kSecUseDataProtectionKeychain] as? Bool == false)
    #expect(q[kSecClass] as? String == kSecClassGenericPassword as String)
    #expect(q[kSecAttrService] as? String == AppIdentity.bundleIdentifier + ".session-key")
    #expect(q[kSecAttrAccount] as? String == "session")
  }

  @Test func provisionCreatesOnceThenLoads() {
    let fake = Fake()
    #expect(fake.store.load() == nil)
    let first = bytes(fake.store.provision())
    #expect(first?.count == 32)
    #expect(fake.adds == 1)
    #expect(bytes(fake.store.provision()) == first)
    #expect(bytes(fake.store.load()) == first)
    #expect(fake.adds == 1)
  }

  @Test func keyIsBoundToHost() {
    let fake = Fake()
    let a = bytes(fake.store.provision())
    fake.host = "synthetic-host-b"
    #expect(bytes(fake.store.load()) != a)
    fake.host = nil
    #expect(fake.store.load() == nil)
    #expect(fake.store.provision() == nil)
  }

  @Test func deniedOrMalformedNeverOverwrites() {
    let fake = Fake()
    fake.readStatus = errSecInteractionNotAllowed
    #expect(fake.store.load() == nil)
    #expect(fake.store.provision() == nil)
    fake.readStatus = nil
    fake.item = Data(repeating: 1, count: 5)
    #expect(fake.store.load() == nil)
    #expect(fake.store.provision() == nil)
    #expect(fake.adds == 0)
  }

  @Test func failedGenerationOrStoreYieldsNil() {
    let fake = Fake()
    fake.randomData = Data(repeating: 1, count: 8)
    #expect(fake.store.provision() == nil)
    fake.randomData = Data(repeating: 1, count: 32)
    fake.addStatus = errSecAuthFailed
    #expect(fake.store.provision() == nil)
    #expect(fake.item == nil)
  }

  @Test func resetInvalidatesOnlyTheSessionKey() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let recovery = RecoveryStore(url: dir.appendingPathComponent("recovery.json"))
    var state = RecoveryState()
    state.hidden = [
      RecoveryRecord(
        window: WindowKey(pid: 10, started: 15, number: 1),
        restore: CGRect(x: 20, y: 30, width: 500, height: 400),
        parked: CGRect(x: 1500, y: 0, width: 500, height: 400))
    ]
    try recovery.save(state)
    let before = try Data(contentsOf: recovery.url)
    let fake = Fake()
    let first = bytes(fake.store.provision())
    fake.deleteStatus = errSecAuthFailed
    #expect(!fake.store.reset())
    #expect(bytes(fake.store.load()) == first)
    fake.deleteStatus = nil
    #expect(fake.store.reset())
    #expect(fake.item == nil)
    #expect(fake.store.reset())
    #expect(fake.store.load() == nil)
    fake.randomData = Data(repeating: 9, count: 32)
    #expect(bytes(fake.store.provision()) != first)
    #expect(try Data(contentsOf: recovery.url) == before)
    #expect(try recovery.load() == state)
  }
}
