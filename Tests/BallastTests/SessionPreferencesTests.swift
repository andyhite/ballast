import AppKit
import BallastCore
import CryptoKit
import SwiftUI
import Testing

@testable import Ballast

final class SessionSandbox {
  private let domain = UUID().uuidString
  lazy var defaults = UserDefaults(suiteName: domain)!
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let key = SymmetricKey(size: .bits256)
  var file: SessionFile { SessionFile(url: directory.appending(path: "Session/latest")) }

  deinit {
    defaults.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: directory)
  }

  @MainActor func launch(time: Double = 10, provision: @escaping () -> Bool = { true })
    -> SessionPreferences
  {
    let store = SessionStore(
      file: file, loadKey: { [key] in key }, clock: { Date(timeIntervalSince1970: time) })
    return SessionPreferences(defaults: defaults, store: store, provision: provision)
  }

  @discardableResult
  func save(_ store: SessionStore) throws -> UUID {
    let hint = SessionHint(
      id: UUID(),
      identity: .init(app: Data(repeating: 1, count: 32), document: Data(repeating: 2, count: 32)),
      space: Configuration.defaults.spaceOrder[0], floating: false, lastSeen: store.now,
      nickname: "Private label")
    let token = try #require(store.generation)
    try #require(store.save([hint], generation: token))
    return try #require(store.generation)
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
    let keys = SessionKeyStoreTests.Fake()
    let preferences = box.launch { keys.store.provision() != nil }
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
    #expect(!store.save(saved, generation: beforeClear))
    #expect(try box.file.read(using: box.key) == nil)
    try box.save(store)
    var provisions = 0
    let reopened = box.launch {
      provisions += 1
      return keys.store.provision() != nil
    }
    #expect(reopened.enabled && provisions == 0)
    let beforeDisable = try #require(reopened.store.generation)
    #expect(reopened.store.load(beforeDisable).first?.nickname == "Private label")
    reopened.setEnabled(false)
    #expect(reopened.store.generation == nil)
    #expect(!box.launch().enabled)
    reopened.setEnabled(true)
    #expect(reopened.enabled && provisions == 1)
    #expect(!reopened.store.save(saved, generation: beforeDisable))
    #expect(try box.file.read(using: box.key) == nil)
    #expect(box.defaults.bool(forKey: "showLayoutInMenuBar") == upgrade)
  }

  @Test func deniedKeyDoesNotGrantConsent() {
    let box = SessionSandbox()
    let preferences = box.launch { false }
    preferences.setEnabled(true)
    #expect(preferences.error != nil)
    #expect(!preferences.enabled && preferences.store.generation == nil)
    #expect(!box.launch().enabled)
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
        press()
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
    try FileManager.default.createDirectory(at: box.file.url, withIntermediateDirectories: true)
    preferences.clear()
    let failed = try render("failed")
    #expect(failed != on)
  }
}
