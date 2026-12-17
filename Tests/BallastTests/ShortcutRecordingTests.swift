import AppKit
import BallastCore
import Combine
import Testing

@testable import Ballast

struct ShortcutRecordingTests {
  @Test(arguments: [
    NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
    NSApplication.didResignActiveNotification,
  ])
  func interruptionsAreScopedToSettingsAndAppDeactivation(_ interruption: Notification.Name) {
    let center = NotificationCenter()
    let settings = NSObject()
    var events: [Notification.Name] = []
    var subscription: AnyCancellable?
    subscription = ShortcutRecording.interruptions(window: settings, center: center)
      .sink {
        events.append($0.name)
        subscription = nil  // record(nil) releases the subscription during delivery.
      }
    defer { subscription?.cancel() }
    center.post(name: NSWindow.didResignKeyNotification, object: NSObject())
    center.post(name: NSWindow.willCloseNotification, object: NSObject())
    #expect(events.isEmpty)

    let source = interruption == NSApplication.didResignActiveNotification ? NSObject() : settings
    center.post(name: interruption, object: source)
    #expect(events == [interruption])
    center.post(name: NSApplication.didResignActiveNotification, object: source)
    #expect(events == [interruption])
  }

  private func refusal(_ keys: String, taken: Bool = false) -> String? {
    ShortcutRecording.refusal(
      of: KeyCombo(keys)!, for: "first",
      shortcuts: [.init(action: "first", keys: "ctrl+g"), .init(action: "second", keys: "opt+h")],
      title: { $0.capitalized }, isTaken: { _ in taken })
  }

  @Test(arguments: ["q", "w", "c", "v", "x", "z", "a", ","])
  func reservedCommands(_ key: String) {
    #expect(refusal("cmd+\(key)") == "⌘\(key.uppercased()) is reserved for standard app commands.")
    #expect(refusal("shift+cmd+\(key)") == nil)
  }

  @Test func conflictsAndTyping() {
    #expect(refusal("opt+h") == "⌥H is already used by Second.")
    #expect(refusal("shift+w") == "⇧W needs ⌃, ⌥ or ⌘.")
    #expect(refusal("cmd+g", taken: true) == "⌘G is used by macOS or another app.")
    #expect(refusal("ctrl+g") == nil)
    #expect(refusal("cmd+g") == nil)
  }
}
