import AppKit
import BallastCore
import Combine

enum ShortcutRecording {
  static func interruptions(window: AnyObject?, center: NotificationCenter = .default)
    -> some Publisher<Notification, Never>
  {
    Publishers.Merge3(
      center.publisher(for: NSWindow.didResignKeyNotification, object: window),
      center.publisher(for: NSWindow.willCloseNotification, object: window),
      center.publisher(for: NSApplication.didResignActiveNotification))
  }

  /// Probe other apps only while Ballast's own shortcuts are unregistered.
  static func refusal(
    of combo: KeyCombo, for action: String, shortcuts: [Configuration.Shortcut],
    title: (String) -> String, isTaken: (KeyCombo) -> Bool
  ) -> String? {
    if combo.modifiers == .command, ["q", "w", "c", "v", "x", "z", "a", ","].contains(combo.key) {
      return "\(combo.symbols) is reserved for standard app commands."
    }
    if let other = shortcuts.first(where: { $0.action != action && KeyCombo($0.keys) == combo }) {
      return "\(combo.symbols) is already used by \(title(other.action))."
    }
    if !combo.isGlobal { return "\(combo.symbols) needs ⌃, ⌥ or ⌘." }
    if isTaken(combo) { return "\(combo.symbols) is used by macOS or another app." }
    return nil
  }
}
