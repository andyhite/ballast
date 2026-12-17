import CoreGraphics
import Foundation

/// A global key: modifiers plus one key, written `ctrl+opt+shift+cmd+<key>` in the file.
/// Keys are named by their ANSI keyboard position (`a`, `1`, `[`, `left`, `space`, `f5`).
public struct KeyCombo: Hashable, Sendable, CustomStringConvertible {
  /// Carbon modifier masks, so the registrar passes them straight through.
  public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let command = Modifiers(rawValue: 1 << 8)
    public static let shift = Modifiers(rawValue: 1 << 9)
    public static let option = Modifiers(rawValue: 1 << 11)
    public static let control = Modifiers(rawValue: 1 << 12)
  }

  public let modifiers: Modifiers
  public let key: String

  /// Enabled shortcuts from Carbon's CopySymbolicHotKeys, ignoring unrelated modifier bits.
  public static func systemShortcuts(_ entries: [[String: Any]]) -> Set<KeyCombo> {
    let relevant: Modifiers = [.command, .shift, .option, .control]
    return entries.reduce(into: Set<KeyCombo>()) { keys, entry in
      guard entry["kHISymbolicHotKeyEnabled"] as? Bool == true,
        let code = entry["kHISymbolicHotKeyCode"] as? UInt32,
        let bits = entry["kHISymbolicHotKeyModifiers"] as? UInt32,
        let combo = KeyCombo(keyCode: code, modifiers: .init(rawValue: bits & relevant.rawValue))
      else { return }
      keys.insert(combo)
    }
  }

  /// Parses `ctrl+opt+g`, in any modifier order and case. Nil for an unknown key or modifier.
  public init?(_ text: String) {
    var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces) }
    guard let key = parts.popLast(), Self.codes[key] != nil else { return nil }
    var modifiers: Modifiers = []
    for part in parts {
      switch part {
      case "ctrl", "control": modifiers.insert(.control)
      case "opt", "option", "alt": modifiers.insert(.option)
      case "shift": modifiers.insert(.shift)
      case "cmd", "command": modifiers.insert(.command)
      default: return nil
      }
    }
    self.modifiers = modifiers
    self.key = key
  }

  /// The combo a key press makes, as the Settings recorder sees it.
  public init?(keyCode: UInt32, modifiers: Modifiers) {
    guard let key = Self.names[keyCode] else { return nil }
    self.modifiers = modifiers
    self.key = key
  }

  public var keyCode: UInt32 { Self.codes[key]! }

  /// Safe to take system-wide: holds Control, Option or Command, or is a function key, so
  /// typing is never swallowed.
  public var isGlobal: Bool {
    !modifiers.isDisjoint(with: [.control, .option, .command])
      || (key.hasPrefix("f") && Int(key.dropFirst()) != nil)
  }

  /// The canonical file form.
  public var description: String {
    let names: [(Modifiers, String)] = [
      (.control, "ctrl"), (.option, "opt"), (.shift, "shift"), (.command, "cmd"),
    ]
    return (names.filter { modifiers.contains($0.0) }.map(\.1) + [key]).joined(separator: "+")
  }

  /// How macOS menus show it: `⌃⌥⇧⌘G`.
  public var symbols: String {
    let marks: [(Modifiers, String)] = [
      (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
    ]
    let glyphs = [
      "left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "tab": "⇥",
      "space": "Space", "delete": "⌫", "forwarddelete": "⌦", "escape": "⎋", "home": "↖",
      "end": "↘", "pageup": "⇞", "pagedown": "⇟",
    ]
    return marks.filter { modifiers.contains($0.0) }.map(\.1).joined()
      + (glyphs[key] ?? key.uppercased())
  }

  /// ANSI virtual key codes (Carbon `kVK_*`).
  // ponytail: ANSI positions only; a layout-aware name needs UCKeyTranslate in the app.
  static let codes: [String: UInt32] = [
    "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
    "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
    "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18,
    "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20,
    "[": 0x21, "i": 0x22, "p": 0x23, "return": 0x24, "l": 0x25, "j": 0x26, "'": 0x27,
    "k": 0x28, ";": 0x29, "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F,
    "tab": 0x30, "space": 0x31, "`": 0x32, "delete": 0x33, "escape": 0x35,
    "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62,
    "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
    "home": 0x73, "pageup": 0x74, "forwarddelete": 0x75, "end": 0x77, "pagedown": 0x79,
    "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
  ]
  static let names = Dictionary(uniqueKeysWithValues: codes.map { ($1, $0) })
}

/// One operation a shortcut can run, by its name in the file.
public struct ShortcutAction: Equatable, Sendable {
  public let name: String
  public let title: String
  public let action: WindowAction

  public init(_ name: String, _ title: String, _ action: WindowAction) {
    self.name = name
    self.title = title
    self.action = action
  }

  /// The Pause or Resume Tiling entry, unbound by default.
  public static let tilingToggle = ShortcutAction(
    "toggle-tiling", "Pause or Resume Tiling", .toggleTiling)

  /// The three Preserve commands, then Remove Anchor, in menu order.
  public static let anchorChoices: [ShortcutAction] = [
    .init("preserve-width", "Preserve Width", .preserve(nil, .width)),
    .init("preserve-height", "Preserve Height", .preserve(nil, .height)),
    .init("preserve-size", "Preserve Size", .preserve(nil, [.width, .height])),
    .init("remove-anchor", "Remove Anchor", .preserve(nil, [])),
  ]

  /// Every action that names no Space, in Settings order.
  public static let fixed: [ShortcutAction] = {
    let step = WindowActions.resizeStep
    var all = LayoutName.all.map {
      ShortcutAction("layout-\($0.rawValue)", "\($0.title) Layout", .setFocusedLayout($0))
    }
    all += [
      .init("cycle-layout", "Cycle Layout", .cycleLayout),
      .init("toggle-monocle", "Toggle Monocle", .toggleMonocle),
      .init("save-layout", "Save Layout to This Setup", .saveFocusedLayout),
    ]
    all += Heading.allCases.map { .init("focus-\($0)", "Focus \($0.title)", .focus($0)) }
    all += [
      .init("focus-next", "Focus Next", .focusNext),
      .init("focus-previous", "Focus Previous", .focusPrevious),
      .init("focus-last", "Last Focused Window", .focusLast),
      .init("overview", "Overview", .toggleOverview),
      .init("compare", "Compare Windows", .toggleCompare),
      .init("rename-window", "Rename Window…", .renameFocusedWindow),
    ]
    all += Heading.allCases.map { .init("swap-\($0)", "Swap \($0.title)", .swap($0)) }
    all.append(.init("swap-main", "Swap with Main", .swapMain))
    all += [
      .init("grow-width", "Wider", .resize(.columns, by: step)),
      .init("shrink-width", "Narrower", .resize(.columns, by: -step)),
      .init("grow-height", "Taller", .resize(.rows, by: step)),
      .init("shrink-height", "Shorter", .resize(.rows, by: -step)),
      .init("toggle-float", "Float or Tile", .toggleFloat),
      .init("maximize", "Maximize or Restore", .toggleMaximize),
      .init("group-track-previous", "Group with Previous Track", .groupTrack(.previous)),
      .init("group-track-next", "Group with Next Track", .groupTrack(.next)),
      .init("split-track", "Split Out of Track", .splitTrack),
      .init("rotate-tracks", "Rotate Tracks", .rotateTracks),
      .init("group-with", "Group With…", .groupWith),
      .init("previous-member", "Previous Group Member", .cycleMember(nil, .previous)),
      .init("next-member", "Next Group Member", .cycleMember(nil, .next)),
      .init("detach-window", "Detach Window", .detachWindow(nil)),
      .init("ungroup", "Ungroup", .ungroup(nil)),
      .init("focus-space-previous", "Previous Space", .showSpaceBefore),
      .init("focus-space-next", "Next Space", .showSpaceAfter),
      .init("previous-space", "Last Used Space", .showPreviousSpace),
    ]
    all += Heading.allCases.map {
      .init("focus-display-\($0)", "Display \($0.title)", .focusDisplay($0))
    }
    all += Heading.allCases.map {
      .init(
        "send-to-display-\($0)", "Send to Display \($0.title)", .sendToDisplay($0, follow: false))
    }
    all += Heading.allCases.map {
      .init(
        "follow-to-display-\($0)", "Send and Follow to Display \($0.title)",
        .sendToDisplay($0, follow: true))
    }
    all += Heading.allCases.map {
      .init(
        "move-space-to-display-\($0)", "Move Space to Display \($0.title)", .moveSpaceToDisplay($0))
    }
    all += anchorChoices
    all.append(.init("inspect-anchor", "Inspect Anchor", .inspectAnchor))
    all.append(.init("tile", "Restore Window Layouts", .restoreWindowLayouts))
    all.append(tilingToggle)
    return all
  }()

  /// Space actions are `<verb>-space-<id>`, so removing a Space can retarget them by ID.
  private static let spaceVerbs:
    [(verb: String, title: String, make: @Sendable (SpaceID) -> WindowAction)] = [
      ("focus", "Show", { .showSpace($0) }),
      ("send-to", "Send to", { .send(to: $0, follow: false) }),
      ("follow-to", "Send and Follow to", { .send(to: $0, follow: true) }),
      ("move-group-to", "Move Group to", { .moveFocusedGroup(to: $0) }),
    ]

  /// Every bindable action for these Spaces: the fixed ones, then each Space's.
  public static func all(spaces: [Configuration.SpaceEntry]) -> [ShortcutAction] {
    fixed
      + spaceVerbs.flatMap { verb in
        spaces.map {
          ShortcutAction(
            "\(verb.verb)-space-\($0.id)", "\(verb.title) \($0.name)",
            verb.make(SpaceID(rawValue: $0.id)))
        }
      }
  }

  /// The action `name` runs, whether or not the Space it names exists. Nil when unknown.
  public static func named(_ name: String) -> ShortcutAction? {
    if let action = fixed.first(where: { $0.name == name }) { return action }
    for verb in spaceVerbs {
      let prefix = "\(verb.verb)-space-"
      guard name.hasPrefix(prefix) else { continue }
      let suffix = name.dropFirst(prefix.count)
      guard let id = UInt64(suffix), suffix == String(id) else { return nil }
      return ShortcutAction(name, "\(verb.title) Space \(id)", verb.make(SpaceID(rawValue: id)))
    }
    return nil
  }

  /// First run and Restore Default Shortcuts use the same bindings.
  public static func defaults(spaces: [Configuration.SpaceEntry]) -> [Configuration.Shortcut] {
    var keys: [(String, String)] = [
      ("layout-stack", "s"), ("layout-floating", "shift+f"), ("layout-monocle", "m"),
      ("layout-bsp", "b"), ("layout-grid", "g"), ("layout-track", "t"),
      ("layout-scrolling", "c"), ("cycle-layout", "l"), ("toggle-monocle", "z"),
      ("maximize", "return"), ("toggle-float", "f"), ("focus-last", "tab"),
      ("overview", "o"), ("compare", "d"),
      ("swap-main", "shift+return"),
      ("focus-next", "n"), ("focus-previous", "p"),
      ("focus-space-previous", "cmd+left"), ("focus-space-next", "cmd+right"),
      ("grow-width", "shift+cmd+right"), ("shrink-width", "shift+cmd+left"),
      ("grow-height", "shift+cmd+down"), ("shrink-height", "shift+cmd+up"),
      ("split-track", "\\"),
      ("rotate-tracks", "shift+t"), ("previous-space", "`"),
      ("focus-display-left", ","), ("focus-display-right", "."),
      ("send-to-display-left", "shift+,"), ("send-to-display-right", "shift+."),
      ("tile", "r"),
    ]
    for heading in Heading.allCases {
      keys.append(("focus-\(heading)", "\(heading)"))
      keys.append(("swap-\(heading)", "shift+\(heading)"))
    }
    for (i, space) in spaces.prefix(9).enumerated() {
      keys.append(("focus-space-\(space.id)", "\(i + 1)"))
      keys.append(("send-to-space-\(space.id)", "shift+\(i + 1)"))
      keys.append(("follow-to-space-\(space.id)", "cmd+\(i + 1)"))
    }
    return keys.map { Configuration.Shortcut(action: $0.0, keys: "ctrl+opt+\($0.1)") }
  }
}

/// Which key combos are registered with macOS and what each runs. Generic over the OS's
/// registration handle so the diffing is checked without registering anything.
public struct HotKeyRegistry<Handle> {
  public struct Entry {
    public let combo: KeyCombo
    public var action: String
    public let handle: Handle
  }

  /// Live registrations by the ID handed to `register`.
  public private(set) var entries: [UInt32: Entry] = [:]
  private var nextID: UInt32 = 1
  /// What each action was bound to when `removeAll` turned the keys off, so an action whose
  /// new key is still refused when they come back gets its working key again.
  private var released: [String: KeyCombo] = [:]

  public init() {}

  public func action(for id: UInt32) -> String? { entries[id]?.action }

  /// The combo each action is registered under now.
  public var bindings: [String: KeyCombo] {
    Dictionary(entries.values.map { ($0.action, $0.combo) }) { first, _ in first }
  }

  /// `wanted` includes suspended actions so clearing a shortcut also forgets its fallback.
  /// An enabled combo stays registered and only takes its new action, unless macOS reserves it.
  /// Every new combo is registered before any old one is dropped. A refused combo is
  /// returned, and its action keeps its working combo (also the one it had before
  /// `removeAll`) when no other action took that. Then every combo no longer used is
  /// unregistered.
  @discardableResult
  public mutating func update(
    _ wanted: [String: KeyCombo], isEnabled: (String) -> Bool = { _ in true },
    systemShortcuts: Set<KeyCombo> = [],
    register: (KeyCombo, UInt32) -> Handle?,
    unregister: (Handle) -> Void
  ) -> [String: KeyCombo] {
    let old = entries
    let held = Dictionary(old.map { ($1.combo, $0) }) { first, _ in first }
    var next: [UInt32: Entry] = [:]
    var refused: [String: KeyCombo] = [:]
    for (action, combo) in wanted.sorted(by: { $0.key < $1.key }) where isEnabled(action) {
      if systemShortcuts.contains(combo) {
        refused[action] = combo
      } else if let id = held[combo], next[id] == nil {
        next[id] = Entry(combo: combo, action: action, handle: old[id]!.handle)
      } else if let handle = register(combo, nextID) {
        next[nextID] = Entry(combo: combo, action: action, handle: handle)
        nextID += 1
      } else {
        refused[action] = combo
      }
    }
    var taken = systemShortcuts.union(next.values.lazy.map(\.combo))
    for (id, entry) in old where refused[entry.action] != nil && !taken.contains(entry.combo) {
      next[id] = entry
      taken.insert(entry.combo)
    }
    for (action, combo) in released.sorted(by: { $0.key < $1.key })
    where refused[action] != nil && !taken.contains(combo)
      && !next.values.contains(where: { $0.action == action })
    {
      guard let handle = register(combo, nextID) else { continue }
      next[nextID] = Entry(combo: combo, action: action, handle: handle)
      nextID += 1
      taken.insert(combo)
    }
    released = released.filter { wanted[$0.key] != nil && !isEnabled($0.key) }
    for (id, entry) in old where next[id] == nil { unregister(entry.handle) }
    entries = next
    return refused
  }

  /// How each action `update` refused stands now, for the menu, Settings and VoiceOver.
  public func conflicts(_ refused: [String: KeyCombo]) -> [ShortcutConflict] {
    let bound = bindings
    return refused.sorted { $0.key < $1.key }.map {
      ShortcutConflict(action: $0.key, requested: $0.value, effective: bound[$0.key])
    }
  }

  /// Unregisters everything while Ballast's keys are off (recording, the tutorial, loss of
  /// permission) or on quit. Edits while off can still remove a remembered binding.
  public mutating func removeAll(
    keeping configured: Set<String>? = nil, unregister: (Handle) -> Void
  ) {
    for entry in entries.values {
      released[entry.action] = entry.combo
      unregister(entry.handle)
    }
    entries = [:]
    if let configured { released = released.filter { configured.contains($0.key) } }
  }
}

/// An action whose configured key macOS or another app holds. The configuration keeps the
/// requested key; `effective` is the previous key still registered for it, if any.
public struct ShortcutConflict: Equatable, Sendable {
  public let action: String
  public let requested: KeyCombo
  public let effective: KeyCombo?

  public init(action: String, requested: KeyCombo, effective: KeyCombo?) {
    self.action = action
    self.requested = requested
    self.effective = effective
  }

  /// `⌃⌥X is used by macOS or another app; ⌃⌥B still works.`
  public var detail: String {
    "\(requested.symbols) is used by macOS or another app; "
      + (effective.map { "\($0.symbols) still works." } ?? "no key runs it.")
  }
}

extension LayoutName {
  public var title: String { self == .bsp ? "BSP" : rawValue.capitalized }
}

extension Heading {
  public var title: String {
    switch self {
    case .left: "Left"
    case .right: "Right"
    case .up: "Up"
    case .down: "Down"
    }
  }
}
