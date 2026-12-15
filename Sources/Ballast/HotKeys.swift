import AppKit
import BallastCore
import Carbon.HIToolbox

extension KeyCombo {
  /// The combo a key press makes, for the Settings recorder and the tutorial.
  init?(event: NSEvent) {
    let flags = event.modifierFlags
    var modifiers: Modifiers = []
    if flags.contains(.control) { modifiers.insert(.control) }
    if flags.contains(.option) { modifiers.insert(.option) }
    if flags.contains(.shift) { modifiers.insert(.shift) }
    if flags.contains(.command) { modifiers.insert(.command) }
    self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers)
  }
}

/// Global keys through Carbon's `RegisterEventHotKey`: system-wide, delivered whichever app is
/// in front, with no Accessibility or Input Monitoring access. Main thread only.
@MainActor
final class HotKeys {
  /// Called with the action name on key down and key up.
  var onPress: (String) -> Void = { _ in }
  var onRelease: (String) -> Void = { _ in }
  private var registry = HotKeyRegistry<EventHotKeyRef>()
  private var handler: EventHandlerRef?
  private static let signature: OSType = 0x424C_5354  // 'BLST'

  init() {
    let types = [
      EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
    ]
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &id)
        let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
        let keys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { keys.fire(id.id, pressed: pressed) }
        return noErr
      }, types.count, types, Unmanaged.passUnretained(self).toOpaque(), &handler)
  }

  /// The combo each action is registered under now.
  var bindings: [String: KeyCombo] { registry.bindings }

  /// Registers `shortcuts`, keeping working keys whose combo did not change. Returns the
  /// shortcuts macOS refused because something else holds the combo, with the old key each
  /// still has.
  @discardableResult
  func update(_ shortcuts: [Configuration.Shortcut]) -> [ShortcutConflict] {
    let wanted = Dictionary(
      shortcuts.compactMap { s in KeyCombo(s.keys).map { (s.action, $0) } }
    ) { first, _ in first }
    let refused = registry.update(wanted, register: Self.register, unregister: Self.unregister)
    return registry.conflicts(refused)
  }

  func removeAll() { registry.removeAll(unregister: Self.unregister) }

  /// Whether macOS or another app already holds `combo`: a system shortcut that is turned on
  /// (Mission Control, Spotlight, input sources), or another app's registered hot key.
  /// Ballast's own keys must be removed first, or they count.
  static func isTaken(_ combo: KeyCombo) -> Bool {
    var list: Unmanaged<CFArray>?
    let relevant = UInt32(cmdKey | shiftKey | optionKey | controlKey)
    if CopySymbolicHotKeys(&list) == noErr,
      let all = list?.takeRetainedValue() as? [[String: Any]]
    {
      let held = all.contains { entry in
        guard entry["kHISymbolicHotKeyEnabled"] as? Bool == true,
          let code = entry["kHISymbolicHotKeyCode"] as? Int,
          let mods = entry["kHISymbolicHotKeyModifiers"] as? Int
        else { return false }
        return UInt32(code) == combo.keyCode && UInt32(mods) & relevant == combo.modifiers.rawValue
      }
      if held { return true }
    }
    guard let probe = register(combo, 0) else { return true }
    unregister(probe)
    return false
  }

  private func fire(_ id: UInt32, pressed: Bool) {
    guard let action = registry.action(for: id) else { return }
    pressed ? onPress(action) : onRelease(action)
  }

  /// Exclusive, so a combo another app registered fails here instead of firing both.
  private static func register(_ combo: KeyCombo, _ id: UInt32) -> EventHotKeyRef? {
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      combo.keyCode, combo.modifiers.rawValue, EventHotKeyID(signature: signature, id: id),
      GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
    return status == noErr ? ref : nil
  }

  private static func unregister(_ ref: EventHotKeyRef) { UnregisterEventHotKey(ref) }
}
