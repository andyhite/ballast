import AppKit
import BallastCore
import CryptoKit
import Security
import SwiftUI
import Synchronization
import Testing

@testable import Ballast

final class SessionSandbox {
  private let domain = UUID().uuidString
  lazy var defaults = UserDefaults(suiteName: domain)!
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let key = SymmetricKey(size: .bits256)
  let keys = SessionKeyStoreTests.Fake()
  var file: SessionFile { SessionFile(url: directory.appending(path: "Session/latest")) }

  deinit {
    defaults.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: directory)
  }

  @MainActor func launch(time: Double = 10) -> SessionPreferences {
    let store = SessionStore(
      file: file, loadKey: { [key] in key }, clock: { Date(timeIntervalSince1970: time) })
    return preferences(for: store)
  }

  @MainActor func resume(_ store: SessionStore) -> SessionPreferences {
    defaults.set("on", forKey: "sessionRestoration")
    return preferences(for: store)
  }

  @MainActor private func preferences(for store: SessionStore) -> SessionPreferences {
    SessionPreferences(
      defaults: defaults, store: store, provision: { self.keys.store.provision() != nil },
      resetKey: { self.keys.store.reset() })
  }

  @discardableResult
  func save(_ store: SessionStore) throws -> UUID {
    let hint = SessionHint(
      id: UUID(),
      identity: .init(app: Data(repeating: 1, count: 32), document: Data(repeating: 2, count: 32)),
      space: Configuration.defaults.spaceOrder[0], floating: false, lastSeen: store.now,
      nickname: "Private label")
    let token = try #require(store.generation)
    return try #require(store.checkpoint([hint], closed: [], generation: token))
  }
}

@Suite @MainActor struct SessionPreferencesTests {
  @Test(arguments: [false, true])
  func consentSurvivesSettingsRecreationButNeverComesFromConfiguration(upgrade: Bool) throws {
    let box = SessionSandbox()
    if upgrade {
      box.defaults.set(true, forKey: "showLayoutInMenuBar")
      let existing = SessionStore(
        enabled: true, file: box.file, loadKey: { [key = box.key] in key })
      try box.save(existing)
    }
    let keys = box.keys
    let preferences = box.launch()
    let store = preferences.store
    #expect(!preferences.enabled && store.generation == nil)
    #expect(keys.item == nil)
    preferences.setEnabled(true)
    #expect(keys.adds == 1)
    #expect(try box.file.read(using: box.key) == nil)
    let beforeClear = try box.save(store)
    let saved = store.load(beforeClear)
    #expect(saved.first?.nickname == "Private label")
    preferences.clear()
    #expect(preferences.enabled && preferences.cleared)
    #expect(store.checkpoint(saved, closed: [], generation: beforeClear) == nil)
    #expect(try box.file.read(using: box.key) == nil)
    try box.save(store)
    let reads = keys.reads
    let reopened = box.launch()
    #expect(reopened.enabled && keys.reads == reads + 1)
    #expect(keys.adds == 2)
    let beforeDisable = try #require(reopened.store.generation)
    #expect(reopened.store.load(beforeDisable).first?.nickname == "Private label")
    reopened.setEnabled(false)
    #expect(reopened.store.generation == nil)
    #expect(!box.launch().enabled)
    reopened.setEnabled(true)
    #expect(reopened.enabled && keys.adds == 3)
    #expect(reopened.store.checkpoint(saved, closed: [], generation: beforeDisable) == nil)
    #expect(try box.file.read(using: box.key) == nil)
    #expect(box.defaults.bool(forKey: "showLayoutInMenuBar") == upgrade)
  }

  @Test func deniedKeyDoesNotGrantConsent() {
    let box = SessionSandbox()
    box.keys.addStatus = errSecAuthFailed
    let preferences = box.launch()
    preferences.setEnabled(true)
    #expect(preferences.error != nil)
    #expect(!preferences.enabled && preferences.store.generation == nil)
    #expect(!box.launch().enabled)
  }

  @Test(arguments: [false, true])
  func unreadableItemBlocksLaunchButFreshConsentReplacesIt(denied: Bool) throws {
    let box = SessionSandbox()
    box.defaults.set("on", forKey: "sessionRestoration")
    box.keys.item = Data(repeating: 1, count: denied ? 32 : 5)
    if denied { box.keys.readStatus = errSecInteractionNotAllowed }
    let preferences = box.launch()
    #expect(preferences.enabled && preferences.store.generation == nil)
    #expect(preferences.error?.contains("session key") == true)
    #expect(box.keys.deletes == 0 && box.keys.adds == 0)
    box.defaults.set("off", forKey: "sessionRestoration")
    let fresh = box.launch()
    fresh.setEnabled(true)
    #expect(fresh.enabled && fresh.error == nil)
    #expect(box.keys.deletes == 1 && box.keys.adds == 1)
    #expect(box.keys.store.load() != nil)
    try box.save(fresh.store)
  }

  @Test func missingKeyOnLaunchAndClearRotateTheActualEncryptionKey() throws {
    let box = SessionSandbox()
    let keys = Mutex(SessionKeyStoreTests.Fake())
    box.defaults.set("on", forKey: "sessionRestoration")
    let store = SessionStore(file: box.file, loadKey: { keys.withLock { $0.store.load() } })
    let preferences = SessionPreferences(
      defaults: box.defaults, store: store,
      provision: { keys.withLock { $0.store.provision() != nil } },
      resetKey: {
        #expect(!FileManager.default.fileExists(atPath: box.file.url.path))
        return keys.withLock { $0.store.reset() }
      })
    #expect(preferences.enabled && preferences.error == nil)
    #expect(keys.withLock { $0.adds } == 1)
    #expect(keys.withLock { $0.deletes } == 0)
    let token = try box.save(store)
    #expect(store.load(token).first?.nickname == "Private label")
    let backup = try Data(contentsOf: box.file.url)
    keys.withLock { $0.randomData = Data(repeating: 8, count: 32) }
    preferences.clear()
    #expect(preferences.cleared && preferences.enabled)
    #expect(keys.withLock { $0.adds } == 2)
    #expect(keys.withLock { $0.deletes } == 1)
    try backup.write(to: box.file.url)
    let current = try #require(store.generation)
    #expect(store.load(current).isEmpty)
    #expect(preferences.error?.contains("on this Mac") == true)
    try box.save(store)
    preferences.setEnabled(false)
    #expect(keys.withLock { $0.item } == nil)
    #expect(keys.withLock { $0.deletes } == 2)
    #expect(preferences.error == nil && !preferences.enabled)
  }

  @Test(arguments: [false, true])
  func clearReportsKeyFailureAndRetriesOnLaunch(deletion: Bool) throws {
    let box = SessionSandbox()
    let preferences = box.launch()
    preferences.setEnabled(true)
    try box.save(preferences.store)
    if deletion {
      box.keys.deleteStatus = errSecAuthFailed
    } else {
      box.keys.addStatus = errSecAuthFailed
    }
    preferences.clear()
    #expect(preferences.enabled && !preferences.cleared)
    #expect(preferences.store.generation == nil)
    #expect(preferences.error?.contains(deletion ? "delete" : "create") == true)
    #expect(!FileManager.default.fileExists(atPath: box.file.url.path))
    box.keys.deleteStatus = nil
    box.keys.addStatus = errSecSuccess
    let retried = box.launch()
    #expect(retried.enabled && retried.error == nil)
    try box.save(retried.store)
  }

  @Test(arguments: [false, true])
  func failedDeletionBlocksOldDataAcrossLaunchAndRetry(clear: Bool) throws {
    let box = SessionSandbox()
    let preferences = box.launch()
    preferences.setEnabled(true)
    let token = try box.save(preferences.store)
    let file = box.file.url
    let bytes = try Data(contentsOf: file)
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    if clear { preferences.clear() } else { preferences.setEnabled(false) }
    #expect(preferences.error != nil && !preferences.cleared)
    #expect(preferences.store.load(token).isEmpty)
    let blocked = box.launch()
    #expect(blocked.error != nil && blocked.store.generation == nil)
    #expect(blocked.enabled == clear)
    #expect(box.keys.deletes == 1)
    if !clear {
      blocked.setEnabled(true)
      #expect(!blocked.enabled && blocked.error != nil)
    }
    try FileManager.default.removeItem(at: file)
    try bytes.write(to: file)
    let retried = box.launch()
    #expect(retried.error == nil && retried.enabled == clear)
    #expect(try box.file.read(using: box.key) == nil)
    if !clear { retried.setEnabled(true) }
    try box.save(retried.store)
  }

  @Test func deniedKeyOnLaunchRetriesAfterAnHourWithoutReplacingSavedData() throws {
    let box = SessionSandbox()
    let time = Mutex(10.0)
    let keys = Mutex(SessionKeyStoreTests.Fake())
    box.defaults.set("on", forKey: "sessionRestoration")
    func launch() -> SessionPreferences {
      let store = SessionStore(
        file: box.file, loadKey: { keys.withLock { $0.store.load() } },
        clock: { Date(timeIntervalSince1970: time.withLock { $0 }) })
      return SessionPreferences(
        defaults: box.defaults, store: store,
        provision: { keys.withLock { $0.store.provision() != nil } },
        resetKey: { keys.withLock { $0.store.reset() } })
    }
    let first = launch()
    try box.save(first.store)
    let bytes = try Data(contentsOf: box.file.url)
    let key = try #require(keys.withLock { $0.item })
    keys.withLock { $0.readStatus = errSecInteractionNotAllowed }
    let denied = launch()
    #expect(denied.enabled && denied.error != nil && denied.store.generation == nil)
    time.withLock { $0 += 3599 }
    #expect(denied.store.generation == nil)
    keys.withLock { $0.readStatus = nil }
    time.withLock { $0 += 1 }
    let token = try #require(denied.store.generation)
    #expect(denied.store.load(token).count == 1)
    #expect(denied.error == nil)
    #expect(try Data(contentsOf: box.file.url) == bytes)
    let (item, adds, deletes) = keys.withLock { ($0.item, $0.adds, $0.deletes) }
    #expect(item == key && adds == 1 && deletes == 0)
    try box.save(denied.store)
  }

  // An offscreen hosting view has no VoiceOver tree. Exercise SwiftUI’s actual button action.
  private struct CaptureButton: PrimitiveButtonStyle {
    let capture: (@escaping () -> Void) -> Void

    func makeBody(configuration: PrimitiveButtonStyleConfiguration) -> some View {
      capture(configuration.trigger)
      return Button(configuration)
    }
  }

  @Test func generalSectionRendersOffscreenAtMinimumWidth() throws {
    _ = NSApplication.shared
    let box = SessionSandbox()
    let preferences = box.launch()
    func render(_ name: String) throws -> Data {
      var clear: (() -> Void)?
      let form = Form { SessionRestorationSettings(preferences: preferences) }
        .formStyle(.grouped)
        .buttonStyle(CaptureButton { clear = $0 })
      let host = NSHostingView(rootView: form)
      host.frame = CGRect(x: 0, y: 0, width: 700, height: 330)
      let window = NSWindow(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      #expect(!window.isVisible)
      if name == "on" {
        try box.save(preferences.store)
        let press = try #require(clear)
        // The button only asks; nothing is deleted until the dialog confirms.
        press()
        #expect(!preferences.cleared)
        #expect(try box.file.read(using: box.key) != nil)
        preferences.clear()
        #expect(preferences.enabled && preferences.cleared)
        #expect(try box.file.read(using: box.key) == nil)
      }
      let png = try #require(rep.representation(using: .png, properties: [:]))
      if let path = ProcessInfo.processInfo.environment["BALLAST_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appending(path: "session-\(name).png"))
      }
      return png
    }
    let off = try render("off")
    preferences.setEnabled(true)
    let on = try render("on")
    #expect(off != on)
    let store = preferences.store
    try box.file.replace(Data("old".utf8), using: SymmetricKey(size: .bits256))
    #expect(store.load(try #require(store.generation)).isEmpty)
    let unreadable = try render("unreadable")
    #expect(unreadable != on)
    preferences.clear()
    try box.file.replace(Data(#"{"version":2}"#.utf8), using: box.key)
    #expect(store.load(try #require(store.generation)).isEmpty)
    let newer = try render("newer")
    #expect(newer != unreadable && newer != on)
    preferences.clear()
    try box.file.replace(Data(#"{"version":1}"#.utf8), using: box.key)
    #expect(store.load(try #require(store.generation)).isEmpty)
    #expect(preferences.error?.contains("Clear Saved Session") == true)
    #expect(try render("readFailed") != on)
    preferences.clear()
    let token = try box.save(store)
    let saved = store.load(token)
    let folder = box.file.url.deletingLastPathComponent().path
    try #require(chmod(folder, 0o500) == 0)
    defer { chmod(folder, 0o700) }
    #expect(store.checkpoint([], closed: Set(saved.map(\.id)), generation: token) == nil)
    #expect(preferences.error?.contains("couldn’t save") == true)
    #expect(try render("writeFailed") != on)
    try #require(chmod(folder, 0o700) == 0)
    preferences.clear()
    try FileManager.default.createDirectory(at: box.file.url, withIntermediateDirectories: true)
    preferences.clear()
    let failed = try render("failed")
    #expect(failed != on)
  }
}
