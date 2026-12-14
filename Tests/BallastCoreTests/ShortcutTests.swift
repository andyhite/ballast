import BallastCore
import CoreGraphics
import Testing

/// A registrar standing in for macOS: refuses `taken`, records what is live.
private final class FakeRegistrar {
  var taken: Set<KeyCombo> = []
  var live: [Int: KeyCombo] = [:]
  var registrations = 0
  private var next = 0

  func register(_ combo: KeyCombo, _ id: UInt32) -> Int? {
    guard !taken.contains(combo), !live.values.contains(combo) else { return nil }
    next += 1
    registrations += 1
    live[next] = combo
    return next
  }

  func unregister(_ handle: Int) {
    #expect(live.removeValue(forKey: handle) != nil, "unregistered a handle twice")
  }
}

private func combo(_ text: String) -> KeyCombo { KeyCombo(text)! }

@Suite struct ShortcutTests {
  @Test func keysParseInAnyOrderAndPrintCanonically() {
    #expect(combo("Opt+CTRL+g") == combo("ctrl+opt+g"))
    #expect(combo("alt+control+command+shift+left").description == "ctrl+opt+shift+cmd+left")
    #expect(combo("ctrl+opt+shift+cmd+left").symbols == "⌃⌥⇧⌘←")
    #expect(combo("ctrl+opt+[").keyCode == 0x21)
    #expect(KeyCombo(keyCode: 0x2E, modifiers: [.control, .option]) == combo("ctrl+opt+m"))
    for bad in ["", "ctrl+", "ctrl+opt+mm", "hyper+g", "ctrl+opt"] { #expect(KeyCombo(bad) == nil) }
    #expect(!combo("shift+g").isGlobal)
    #expect(!combo("forwarddelete").isGlobal)
    #expect(combo("f5").isGlobal && combo("cmd+g").isGlobal)
  }

  @Test func defaultsBindEveryLayoutAndOperationWithoutConflicts() throws {
    let config = Configuration.defaults
    #expect(config.validate().isEmpty)
    let bound = Set(config.shortcuts.map(\.action))
    let required =
      LayoutName.all.map { "layout-\($0.rawValue)" } + [
        "cycle-layout", "toggle-monocle", "maximize", "group-track-previous", "group-track-next",
        "split-track", "rotate-tracks", "grow-width", "shrink-width", "grow-height",
        "shrink-height", "toggle-float", "focus-left", "swap-right", "focus-display-left",
        "send-to-display-right", "previous-space",
      ]
      + config.spaces.flatMap {
        ["focus-space-\($0.id)", "send-to-space-\($0.id)", "follow-to-space-\($0.id)"]
      }
    for name in required { #expect(bound.contains(name), "\(name) has no default key") }
    // Every binding runs an action from the one catalog, and names resolve back to it.
    let catalog = ShortcutAction.all(spaces: config.spaces)
    #expect(Set(catalog.map(\.name)).count == catalog.count)
    for action in catalog { #expect(ShortcutAction.named(action.name)?.action == action.action) }
    #expect(bound.isSubset(of: Set(catalog.map(\.name))))
    #expect(
      ShortcutAction.named("layout-monocle")?.action == .setFocusedLayout(.monocle),
      "a direct layout key is a temporary choice, never a save")
  }

  @Test func validationReportsConflictsUnknownActionsAndBadKeys() {
    var config = Configuration.defaults
    config.shortcuts = [
      .init(action: "layout-grid", keys: "ctrl+opt+g"),
      .init(action: "layout-bsp", keys: "opt+ctrl+G"),
      .init(action: "zoom", keys: "ctrl+opt+z"),
      .init(action: "maximize", keys: "ctrl+opt+banana"),
      .init(action: "tile", keys: "shift+t"),
      .init(action: "focus-space-99", keys: "ctrl+opt+9"),
    ]
    let issues = config.validate()
    #expect(
      issues.map(\.path) == [
        "shortcuts[1].keys", "shortcuts[2].action", "shortcuts[3].keys", "shortcuts[4].keys",
        "shortcuts[5].action",
      ])
    #expect(issues[0].message.contains("conflicts with shortcuts[0] (layout-grid)"))
  }

  @Test func reloadReplacesKeysWithoutLeakingAndKeepsWorkingKeysOnConflict() {
    let os = FakeRegistrar()
    var registry = HotKeyRegistry<Int>()
    func update(_ wanted: [String: KeyCombo]) -> [String: KeyCombo] {
      registry.update(wanted, register: os.register, unregister: os.unregister)
    }
    func live() -> Set<KeyCombo> { Set(os.live.values) }

    #expect(update(["a": combo("ctrl+opt+a"), "b": combo("ctrl+opt+b")]).isEmpty)
    #expect(live() == [combo("ctrl+opt+a"), combo("ctrl+opt+b")])

    // A reload with the same keys registers nothing again; swapping two keys reuses both.
    let before = os.registrations
    #expect(update(["a": combo("ctrl+opt+b"), "b": combo("ctrl+opt+a")]).isEmpty)
    #expect(os.registrations == before)
    #expect(registry.bindings == ["a": combo("ctrl+opt+b"), "b": combo("ctrl+opt+a")])

    // A key another app holds is refused; the action keeps the key that works.
    os.taken = [combo("ctrl+opt+x")]
    let refused = update(["a": combo("ctrl+opt+x"), "b": combo("ctrl+opt+a")])
    #expect(refused == ["a": combo("ctrl+opt+x")])
    #expect(registry.bindings == ["a": combo("ctrl+opt+b"), "b": combo("ctrl+opt+a")])
    #expect(live() == [combo("ctrl+opt+a"), combo("ctrl+opt+b")])

    // Unless another action took that key: then the refused action is unbound.
    #expect(update(["a": combo("ctrl+opt+x"), "b": combo("ctrl+opt+b")]).count == 1)
    #expect(registry.bindings == ["b": combo("ctrl+opt+b")])
    #expect(live() == [combo("ctrl+opt+b")])

    // Removed bindings are unregistered; pause and quit leave nothing.
    #expect(update(["c": combo("ctrl+opt+c")]).isEmpty)
    #expect(live() == [combo("ctrl+opt+c")])
    registry.removeAll(unregister: os.unregister)
    #expect(os.live.isEmpty && registry.entries.isEmpty)
    // Resume registers again from nothing.
    #expect(update(["c": combo("ctrl+opt+c")]).isEmpty)
    #expect(live() == [combo("ctrl+opt+c")])
    #expect(registry.action(for: registry.entries.keys.first!) == "c")
  }

  @Test func heldResizeStopsAtTheConstraint() {
    let w = (0..<2).map { WindowID(pid: 5, number: $0) }
    let minimum = CGSize(width: 400, height: 200)
    for layout in [LayoutName.stack, .bsp, .track, .scrolling] {
      var state = SpaceLayoutState(layout: layout)
      var input = LayoutInput(
        bounds: CGRect(x: 0, y: 0, width: 1200, height: 800), gap: 8, windows: w,
        minimums: [w[1]: minimum])
      var steps = 0
      // The app repeats a held key while each step changes something.
      while state.resize(w[0], axis: .columns, by: WindowActions.resizeStep, in: &input) {
        steps += 1
        #expect(steps < 100, "\(layout.rawValue) never reached its constraint")
        if steps >= 100 { break }
      }
      let tiles = state.arrange(input, focus: w[0]).tiles
      let other = tiles.first { $0.window == w[1] }
      #expect(steps > 0, "\(layout.rawValue) did not grow at all")
      #expect(
        other.map { $0.frame.width >= minimum.width } ?? true,
        "\(layout.rawValue) pushed the neighbour below its minimum")
      #expect(!state.resize(w[0], axis: .columns, by: WindowActions.resizeStep, in: &input))
    }
  }
}
