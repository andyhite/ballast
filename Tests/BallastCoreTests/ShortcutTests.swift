import BallastCore
import CoreGraphics
import Foundation
import Testing

/// A registrar standing in for macOS: refuses `taken`, records what is live.
final class FakeRegistrar {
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
  @Test func systemShortcutsKeepOnlyEnabledAssignedKeysAndSupportedModifiers() {
    func entry(_ code: UInt32, enabled: Bool) -> [String: Any] {
      [
        "kHISymbolicHotKeyEnabled": enabled,
        "kHISymbolicHotKeyCode": code,
        "kHISymbolicHotKeyModifiers": UInt32.max,
      ]
    }
    let keys = KeyCombo.systemShortcuts([
      entry(0x2E, enabled: true), entry(0x00, enabled: false), entry(65535, enabled: true),
    ])
    #expect(keys == [combo("ctrl+opt+shift+cmd+m")])
  }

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
        "cycle-layout", "toggle-monocle", "maximize",
        "split-track", "rotate-tracks", "grow-width", "shrink-width", "grow-height",
        "shrink-height", "toggle-float", "focus-left", "swap-right", "focus-display-left",
        "send-to-display-right", "previous-space", "focus-last", "swap-main",
      ]
      + config.spaces.flatMap {
        ["focus-space-\($0.id)", "send-to-space-\($0.id)", "follow-to-space-\($0.id)"]
      }
    for name in required { #expect(bound.contains(name), "\(name) has no default key") }
    let keys = Set(config.shortcuts.map { combo($0.keys) })
    #expect(keys.count == config.shortcuts.count)
    for key in ["opt+cmd+left", "opt+cmd+right", "ctrl+opt+space"] {
      #expect(!keys.contains(combo(key)))
    }
    // Every binding runs an action from the one catalog, and names resolve back to it.
    let catalog = ShortcutAction.all(spaces: config.spaces)
    #expect(Set(catalog.map(\.name)).count == catalog.count)
    for action in catalog { #expect(ShortcutAction.named(action.name)?.action == action.action) }
    #expect(bound.isSubset(of: Set(catalog.map(\.name))))
    #expect(
      ShortcutAction.named("layout-monocle")?.action == .setFocusedLayout(.monocle),
      "a direct layout key is a temporary choice, never a save")
  }

  @Test func groupActionsAreUnboundAndMoveGroupRetargetsBySpace() throws {
    var config = Configuration.defaults
    let bound = Set(config.shortcuts.map(\.action))
    let source = config.spaceOrder[0]
    let destination = config.spaceOrder[1]
    let id = source.rawValue
    for name in [
      "group-with", "previous-member", "next-member", "detach-window", "ungroup",
      "group-track-previous", "group-track-next", "move-group-to-space-\(id)",
    ] {
      #expect(ShortcutAction.named(name) != nil)
      #expect(!bound.contains(name), "\(name) must start unbound")
    }
    config.shortcuts.append(.init(action: "move-group-to-space-\(id)", keys: "ctrl+opt+7"))
    try config.removeSpace(source, into: destination)
    let loaded = try Configuration.parse(config.encoded())
    let shortcut = try #require(loaded.shortcuts.first { $0.keys == "ctrl+opt+7" })
    #expect(ShortcutAction.named(shortcut.action)?.action == .moveFocusedGroup(to: destination))
    #expect(Tutorial.action(for: combo(shortcut.keys), in: loaded) == nil)
  }

  @Test func overviewCanBeReboundWithoutRunningInTheTutorial() throws {
    var config = Configuration.defaults
    let i = try #require(config.shortcuts.firstIndex { $0.action == "overview" })
    #expect(KeyCombo(config.shortcuts[i].keys) == combo("ctrl+opt+o"))
    config.shortcuts[i].keys = "cmd+shift+o"
    let loaded = try Configuration.parse(config.encoded())
    #expect(loaded.shortcuts[i] == config.shortcuts[i])
    #expect(ShortcutAction.named(loaded.shortcuts[i].action)?.action == .toggleOverview)
    #expect(Tutorial.action(for: combo("cmd+shift+o"), in: loaded) == nil)
  }

  @Test func compareDefaultsToCtrlOptDAndStaysOutOfTheTutorial() throws {
    let config = Configuration.defaults
    let entry = try #require(config.shortcuts.first { $0.action == "compare" })
    #expect(KeyCombo(entry.keys) == combo("ctrl+opt+d"))
    #expect(ShortcutAction.named("compare")?.action == .toggleCompare)
    #expect(Tutorial.action(for: combo("ctrl+opt+d"), in: config) == nil)
    // An older file without the entry keeps its own bindings; nothing is added or unbound.
    var old = config
    old.shortcuts.removeAll { $0.action == "compare" }
    let i = try #require(old.shortcuts.firstIndex { $0.action == "overview" })
    old.shortcuts[i].keys = "ctrl+opt+d"
    let loaded = try Configuration.parse(old.encoded())
    #expect(loaded.shortcuts == old.shortcuts)
    var custom = loaded
    custom.shortcuts.append(.init(action: "compare", keys: "cmd+shift+d"))
    let rebound = try Configuration.parse(custom.encoded())
    #expect(rebound.shortcuts == custom.shortcuts)
  }

  @Test func moveSpaceToDisplayIsBindableButUnboundByDefault() {
    let config = Configuration.defaults
    let bound = Set(config.shortcuts.map(\.action))
    for heading in Heading.allCases {
      let name = "move-space-to-display-\(heading)"
      #expect(ShortcutAction.named(name)?.action == .moveSpaceToDisplay(heading))
      #expect(!bound.contains(name))
    }
  }

  @Test func tilingToggleIsCatalogedUnboundAndPlansNothing() {
    let entry = ShortcutAction.tilingToggle
    #expect(entry.name == "toggle-tiling" && entry.title == "Pause or Resume Tiling")
    #expect(ShortcutAction.named("toggle-tiling") == entry)
    #expect(ShortcutAction.all(spaces: []).contains(entry))
    #expect(!Configuration.defaults.shortcuts.contains { $0.action == entry.name })
    var model = SpaceModel(configuration: .defaults)
    let before = model
    #expect(WindowActions.plan(.toggleTiling, model: &model, context: ActionContext()) == .none)
    #expect(model == before)
  }

  @Test func anchorCommandsAreCatalogedUnboundAndPlanNothing() throws {
    let choices = ShortcutAction.anchorChoices
    #expect(
      choices.map(\.name) == [
        "preserve-width", "preserve-height", "preserve-size", "remove-anchor",
      ])
    #expect(
      choices.map(\.action) == [
        .preserve(nil, .width), .preserve(nil, .height), .preserve(nil, [.width, .height]),
        .preserve(nil, []),
      ])
    let inspect = try #require(ShortcutAction.named("inspect-anchor"))
    #expect(inspect.title == "Inspect Anchor" && inspect.action == .inspectAnchor)
    let all = ShortcutAction.all(spaces: [])
    let bound = Set(Configuration.defaults.shortcuts.map(\.action))
    for entry in choices + [inspect] {
      #expect(ShortcutAction.named(entry.name) == entry)
      #expect(all.contains(entry) && !bound.contains(entry.name))
      var model = SpaceModel(configuration: .defaults)
      let before = model
      #expect(WindowActions.plan(entry.action, model: &model, context: ActionContext()) == .none)
      #expect(model == before)
    }
  }

  @Test func anchorKeyDispatchesTheBoundCommand() throws {
    var config = Configuration.defaults
    config.shortcuts.append(.init(action: "preserve-size", keys: "ctrl+opt+shift+cmd+x"))
    let parsed = try Configuration.parse(config.encoded())
    let binding = try #require(
      parsed.shortcuts.first { KeyCombo($0.keys) == combo("ctrl+opt+shift+cmd+x") })
    #expect(ShortcutAction.named(binding.action)?.action == .preserve(nil, [.width, .height]))
  }

  @Test func numberKeysStayWithTheirSpacesUntilDefaultsAreRestored() throws {
    var config = Configuration.defaults
    let original = config.shortcuts
    let third = config.spaceOrder[2]
    let fifth = try config.addSpace()
    config.moveSpace(third, to: 0)
    #expect(config.shortcuts == original)
    #expect(!config.shortcuts.contains { $0.keys == "ctrl+opt+5" })

    let restored = ShortcutAction.defaults(spaces: config.spaces)
    let keys = Dictionary(uniqueKeysWithValues: restored.map { ($0.action, $0.keys) })
    #expect(keys["focus-space-\(third.rawValue)"] == "ctrl+opt+1")
    #expect(keys["focus-space-\(fifth.rawValue)"] == "ctrl+opt+5")
    #expect(keys["group-track-previous"] == nil && keys["group-track-next"] == nil)
    #expect(keys["cycle-layout"] == "ctrl+opt+l")
  }

  @Test func spaceArrowsFollowTheFocusedDisplayInCurrentOrder() throws {
    let config = Configuration.defaults
    var model = SpaceModel(configuration: config)
    let ids = model.spaceOrder
    let context = ActionContext(
      resolution: config.resolution(for: DisplaySetup(hasBuiltIn: false, externalCount: 2)))
    func press(_ key: String) throws -> ActionStep {
      let binding = try #require(config.shortcuts.first { KeyCombo($0.keys) == combo(key) })
      let action = try #require(ShortcutAction.named(binding.action))
      return WindowActions.plan(action.action, model: &model, context: context)
    }

    // The other display was last used. Its Spaces must not be part of either step.
    model.focusSpace(ids[1])
    model.focusSpace(ids[0])
    #expect(try press("ctrl+opt+cmd+left") == .none)
    #expect(try press("ctrl+opt+cmd+right") == .show(ids[2]))
    #expect(try press("ctrl+opt+`") == .show(ids[1]))
    model.focusSpace(ids[2])
    #expect(try press("ctrl+opt+cmd+right") == .none)
    #expect(try press("ctrl+opt+cmd+left") == .show(ids[0]))
    model.moveSpace(ids[2], to: 0)
    #expect(try press("ctrl+opt+cmd+right") == .show(ids[0]))
    #expect(try press("ctrl+opt+cmd+left") == .none)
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

  @Test func loadingOldShortcutsFreesTheRetiredKeyAndKeepsCustomRestoreKeys() throws {
    var config = Configuration.defaults
    config.shortcuts = [
      .init(action: "show-all", keys: "ctrl+opt+a"), .init(action: "tile", keys: "ctrl+opt+b"),
    ]
    let loaded = try Configuration.parse(JSONEncoder().encode(config))
    #expect(loaded.shortcuts == [config.shortcuts[1]])
    #expect(ShortcutAction.named("show-all") == nil)
    #expect(ShortcutAction.named("tile")?.action == .restoreWindowLayouts)
  }

  @Test func reloadReplacesKeysWithoutLeakingAndKeepsWorkingKeysOnConflict() {
    let os = FakeRegistrar()
    var registry = HotKeyRegistry<Int>()
    func update(_ wanted: [String: KeyCombo]) -> [String: KeyCombo] {
      registry.update(wanted, register: os.register, unregister: os.unregister)
    }
    func live() -> Set<KeyCombo> { Set(os.live.values) }

    // The first registration of a held key leaves the action with no key at all.
    os.taken = [combo("ctrl+opt+x")]
    let first = registry.conflicts(update(["a": combo("ctrl+opt+x")]))
    #expect(first == [.init(action: "a", requested: combo("ctrl+opt+x"), effective: nil)])
    #expect(first[0].detail == "⌃⌥X is used by macOS or another app; no key runs it.")
    #expect(registry.bindings.isEmpty)
    os.taken = []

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
    // Presented as the key asked for and the key that fires, which is the registered one.
    let kept = registry.conflicts(refused)
    #expect(
      kept == [
        .init(action: "a", requested: combo("ctrl+opt+x"), effective: combo("ctrl+opt+b"))
      ])
    #expect(kept[0].effective == registry.bindings["a"])
    #expect(kept[0].detail == "⌃⌥X is used by macOS or another app; ⌃⌥B still works.")

    // Pause, lose and regain access while paused, then resume with the same conflict.
    let toggle = ShortcutAction.tilingToggle.name
    let resumeKey = combo("ctrl+opt+j")
    var full = ["a": combo("ctrl+opt+x"), "b": combo("ctrl+opt+a"), toggle: resumeKey]
    func pause() -> [String: KeyCombo] {
      registry.update(
        full, isEnabled: { $0 == toggle },
        register: os.register, unregister: os.unregister)
    }
    registry.removeAll(unregister: os.unregister)
    #expect(pause().isEmpty)
    #expect(live() == [resumeKey])
    registry.removeAll(unregister: os.unregister)
    #expect(pause().isEmpty)
    full[toggle] = nil
    let afterPause = update(full)
    #expect(registry.conflicts(afterPause) == kept)
    #expect(registry.bindings["a"] == combo("ctrl+opt+b"))
    #expect(live() == [combo("ctrl+opt+a"), combo("ctrl+opt+b")])

    // Recording another shortcut releases all keys before applying the edit.
    registry.removeAll(unregister: os.unregister)
    let afterRecording = update(full)
    #expect(registry.conflicts(afterRecording) == kept)
    full["b"] = combo("ctrl+opt+k")
    let afterEdit = update(full)
    #expect(registry.conflicts(afterEdit) == kept)
    #expect(live() == [combo("ctrl+opt+k"), combo("ctrl+opt+b")])

    // Unless another action took that key: then the refused action is unbound.
    let lost = update(["a": combo("ctrl+opt+x"), "b": combo("ctrl+opt+b")])
    #expect(lost.count == 1)
    #expect(registry.bindings == ["b": combo("ctrl+opt+b")])
    #expect(live() == [combo("ctrl+opt+b")])
    #expect(registry.conflicts(lost)[0].effective == nil)
    #expect(registry.conflicts(lost)[0].detail.hasSuffix("no key runs it."))

    // Once the other app lets go, retrying the same keys binds it and nothing is reported.
    os.taken = []
    let retried = update(["a": combo("ctrl+opt+x"), "b": combo("ctrl+opt+b")])
    #expect(registry.conflicts(retried).isEmpty)
    #expect(registry.bindings == ["a": combo("ctrl+opt+x"), "b": combo("ctrl+opt+b")])

    // Removed bindings are unregistered; losing permission and quitting leave nothing.
    #expect(update(["c": combo("ctrl+opt+c")]).isEmpty)
    #expect(live() == [combo("ctrl+opt+c")])
    registry.removeAll(unregister: os.unregister)
    #expect(os.live.isEmpty && registry.entries.isEmpty)
    // Restoring permission registers again from nothing.
    #expect(update(["c": combo("ctrl+opt+c")]).isEmpty)
    #expect(live() == [combo("ctrl+opt+c")])
    #expect(registry.action(for: registry.entries.keys.first!) == "c")

    // Keys turned off (recording, the tutorial, lost permission), even twice, are no conflict;
    // when they come back the action keeps its working key while the new one is refused.
    os.taken = [combo("ctrl+opt+y")]
    registry.removeAll(unregister: os.unregister)
    registry.removeAll(unregister: os.unregister)
    let resumed = update(["c": combo("ctrl+opt+y")])
    #expect(registry.bindings == ["c": combo("ctrl+opt+c")])
    #expect(
      registry.conflicts(resumed) == [
        .init(action: "c", requested: combo("ctrl+opt+y"), effective: combo("ctrl+opt+c"))
      ])
    #expect(live() == [combo("ctrl+opt+c")])
  }

  @Test(arguments: [false, true])
  func pausedResetForgetsTrackKeyBeforeARefusedReload(reloadWhilePaused: Bool) {
    let os = FakeRegistrar()
    var registry = HotKeyRegistry<Int>()
    let track = "group-track-next"
    let old = combo("opt+cmd+right")
    let reserved = combo("ctrl+opt+space")
    let defaults = Dictionary(
      uniqueKeysWithValues: ShortcutAction.defaults(spaces: Configuration.defaults.spaces)
        .map { ($0.action, combo($0.keys)) })
    var keys = defaults
    func update(paused: Bool) -> [ShortcutConflict] {
      let refused = registry.update(
        keys, isEnabled: { !paused || $0 == ShortcutAction.tilingToggle.name },
        systemShortcuts: [reserved], register: os.register, unregister: os.unregister)
      return registry.conflicts(refused)
    }

    keys[track] = old
    #expect(update(paused: false).isEmpty)
    #expect(os.live.values.contains(old))
    registry.removeAll(unregister: os.unregister)
    #expect(update(paused: true).isEmpty)
    keys = defaults
    #expect(update(paused: true).isEmpty)
    #expect(os.live.isEmpty)
    if !reloadWhilePaused { #expect(update(paused: false).isEmpty) }

    keys[track] = reserved
    if reloadWhilePaused { #expect(update(paused: true).isEmpty) }
    let conflicts = update(paused: false)
    #expect(conflicts == [.init(action: track, requested: reserved, effective: nil)])
    #expect(conflicts.first?.detail == "⌃⌥Space is used by macOS or another app; no key runs it.")
    #expect(registry.bindings[track] == nil)
    #expect(Set(os.live.values) == Set(defaults.values))
  }

  @Test func clearingWhileAccessIsLostForgetsOnlyTheRemovedKey() {
    let os = FakeRegistrar()
    var registry = HotKeyRegistry<Int>()
    let grid = combo("ctrl+opt+g")
    let track = combo("opt+cmd+right")
    registry.update(
      ["layout-grid": grid, "group-track-next": track],
      register: os.register, unregister: os.unregister)
    registry.removeAll(unregister: os.unregister)
    registry.removeAll(keeping: ["layout-grid"], unregister: os.unregister)

    let requested = [
      "layout-grid": combo("ctrl+opt+k"), "group-track-next": combo("ctrl+opt+space"),
    ]
    let refused = registry.update(
      requested, systemShortcuts: Set(requested.values),
      register: os.register, unregister: os.unregister)
    #expect(refused == requested)
    #expect(registry.bindings == ["layout-grid": grid])
    #expect(Set(os.live.values) == [grid])
  }

  @Test func systemShortcutsOverrideEvenRegistrationsCarbonWouldAccept() {
    let os = FakeRegistrar()
    var registry = HotKeyRegistry<Int>()
    let old = combo("ctrl+opt+l")
    let requested = combo("ctrl+opt+space")
    func update(_ key: KeyCombo, reserved: Set<KeyCombo>) -> [ShortcutConflict] {
      let refused = registry.update(
        ["cycle-layout": key], systemShortcuts: reserved, register: os.register,
        unregister: os.unregister)
      return registry.conflicts(refused)
    }

    #expect(update(old, reserved: []).isEmpty)
    let fallback = ShortcutConflict(action: "cycle-layout", requested: requested, effective: old)
    #expect(update(requested, reserved: [requested]) == [fallback])
    #expect(os.registrations == 1)
    registry.removeAll(unregister: os.unregister)
    #expect(update(requested, reserved: [requested]) == [fallback])
    #expect(Set(os.live.values) == [old])

    // A newly enabled system key cannot be reused as a fallback or as a live binding.
    let unbound = ShortcutConflict(action: "cycle-layout", requested: requested, effective: nil)
    #expect(update(requested, reserved: [requested, old]) == [unbound])
    #expect(os.live.isEmpty)
    #expect(update(requested, reserved: []).isEmpty)
    #expect(registry.bindings["cycle-layout"] == requested)
    #expect(update(requested, reserved: [requested]) == [unbound])
    #expect(os.live.isEmpty)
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

  /// The supervised report: Stack on a 3360 pt display, two resizable tiles, primary at 1970
  /// or 2020 after a divider drag. The default chords reach the width actions, and each step
  /// moves the shared divider exactly 50 pt from either tile, in both directions.
  @Test func widthKeysStepTheStackDividerBothWays() throws {
    let defaults = Dictionary(
      uniqueKeysWithValues: Configuration.defaults.shortcuts.map { ($0.action, $0.keys) })
    let arrows: [(String, String, UInt32, CGFloat)] = [
      ("grow-width", "ctrl+opt+shift+cmd+right", 0x7C, WindowActions.resizeStep),
      ("shrink-width", "ctrl+opt+shift+cmd+left", 0x7B, -WindowActions.resizeStep),
    ]
    for (name, keys, code, delta) in arrows {
      let key = try #require(defaults[name].flatMap(KeyCombo.init))
      #expect(key == combo(keys) && key.keyCode == code)
      #expect(key.modifiers == [.control, .option, .shift, .command])
      #expect(ShortcutAction.named(name)?.action == .resize(.columns, by: delta))
    }

    let (primary, column) = (WindowID(pid: 5, number: 1), WindowID(pid: 6, number: 1))
    var model = SpaceModel(names: ["One"])
    for window in [primary, column] { model.adopt(window, into: model.spaceOrder[0]) }
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 25, width: 3360, height: 1865), windows: [primary, column])
    func widths(_ state: SpaceLayoutState) -> [CGFloat] {
      state.arrange(input, focus: nil).tiles.map(\.frame.width)
    }
    func press(_ name: String, on window: WindowID, _ state: inout SpaceLayoutState) -> Bool {
      model.focus(window)
      let action = ShortcutAction.named(name)!.action
      guard
        case .resize(let id, let axis, let delta, nil) = WindowActions.plan(
          action, model: &model, context: ActionContext())
      else { return false }
      #expect(id == window)
      return state.resize(id, axis: axis, by: delta, in: &input)
    }
    for start: CGFloat in [1970, 2020] {
      var state = SpaceLayoutState(layout: .stack, primaryRatio: start / 3360)
      #expect(widths(state) == [start, 3360 - start])
      #expect(press("shrink-width", on: primary, &state))
      #expect(widths(state) == [start - 50, 3410 - start])
      #expect(press("grow-width", on: primary, &state))
      #expect(widths(state) == [start, 3360 - start])
      #expect(press("grow-width", on: primary, &state))
      #expect(widths(state) == [start + 50, 3310 - start])
      // From the column the same keys move the same divider the other way.
      #expect(press("grow-width", on: column, &state))
      #expect(widths(state) == [start, 3360 - start])
      #expect(press("shrink-width", on: column, &state))
      #expect(widths(state) == [start + 50, 3310 - start])
    }
  }

  /// Stands in for the window worker and the run loop: steps and timers wait until the test
  /// delivers them, in any order.
  @MainActor private final class RepeatRig {
    let held = HeldResize()
    var steps: [String] = []
    var completions: [@MainActor @Sendable (Bool) -> Void] = []
    struct Pending {
      let delay: TimeInterval
      let work: @MainActor () -> Void
    }
    var timers: [Pending] = []

    init() {
      held.step = { [self] name, done in
        steps.append(name)
        completions.append(done)
      }
      held.schedule = { [self] delay, work in timers.append(Pending(delay: delay, work: work)) }
    }

    /// The worker finishes the step it was asked for at `index`.
    func complete(_ index: Int, changed: Bool = true) { completions[index](changed) }
    func fire(_ index: Int) { timers[index].work() }
  }

  @MainActor @Test func aLateCompletionFromAnEarlierTapCannotRepeatTheNextPress() {
    let rig = RepeatRig()
    rig.held.press("grow-width")
    rig.held.release("grow-width")
    rig.held.press("grow-width")
    #expect(rig.steps.count == 2)
    // The first tap's worker answers after the second press: nothing is scheduled for it.
    rig.complete(0)
    #expect(rig.timers.isEmpty)
    // The second press's own completion starts its single chain at the initial delay.
    rig.complete(1)
    #expect(rig.timers.map(\.delay) == [HeldResize.initialDelay])
    rig.held.release("grow-width")
    rig.fire(0)
    #expect(rig.steps.count == 2)
  }

  @MainActor @Test func anObsoleteTimerCannotStepWhileTheSameKeyIsHeldAgain() {
    let rig = RepeatRig()
    rig.held.press("grow-width")
    rig.complete(0)
    rig.held.release("grow-width")
    rig.held.press("grow-width")
    // The first tap's 300 ms timer fires during the second press.
    rig.fire(0)
    #expect(rig.steps.count == 2, "an obsolete timer ran a step")
    rig.complete(1)
    rig.fire(1)
    #expect(rig.steps.count == 3)
    #expect(rig.timers.map(\.delay) == [HeldResize.initialDelay, HeldResize.initialDelay])
  }

  @MainActor @Test func twoQuickTapsStepTwiceThenAHoldMakesOneChain() {
    let rig = RepeatRig()
    for _ in 0..<2 {
      rig.held.press("grow-width")
      rig.complete(rig.steps.count - 1)
      rig.held.release("grow-width")
    }
    for index in rig.timers.indices { rig.fire(index) }
    #expect(rig.steps.count == 2)

    rig.held.press("grow-width")
    #expect(rig.steps.count == 3)
    // Hold through five repeats: one step per timer, at the repeat cadence after the first.
    for round in 0..<5 {
      rig.complete(rig.steps.count - 1)
      rig.fire(rig.timers.count - 1)
      #expect(rig.steps.count == 4 + round)
    }
    #expect(
      rig.timers.suffix(5).map(\.delay)
        == [HeldResize.initialDelay] + Array(repeating: HeldResize.repeatInterval, count: 4))
    // The two taps' timers fire again during the hold and stay inert.
    for index in 0..<2 { rig.fire(index) }
    #expect(rig.steps.count == 8)
  }

  @MainActor @Test(arguments: [false, true])
  func handDragStopsAHeldResizeEvenBetweenTicks(released: Bool) {
    let rig = RepeatRig()
    var gate = DragActionGate()
    let start = gate.generation
    rig.held.press("grow-width")
    rig.complete(0)
    gate.window = WindowID(pid: 10, number: 1)
    if released { gate.window = nil }
    rig.fire(0)
    var reports: [String] = []
    rig.complete(1, changed: gate.allows(heldSince: start) { reports.append($0) })
    #expect(rig.timers.count == 1)
    #expect(reports.count == (released ? 0 : 1))
    gate.window = nil
    #expect(gate.allows(heldSince: gate.generation) { reports.append($0) })
  }

  @MainActor @Test func theChainStopsOnReleaseAConstraintSwitchingKeysAndStop() {
    // Release.
    var rig = RepeatRig()
    rig.held.press("grow-width")
    rig.complete(0)
    rig.held.release("grow-width")
    rig.fire(0)
    #expect(rig.steps.count == 1)

    // A constraint: the step changed nothing, so nothing is scheduled.
    rig = RepeatRig()
    rig.held.press("grow-width")
    rig.complete(0, changed: false)
    #expect(rig.timers.isEmpty)

    // Releasing another key leaves the chain; pressing another key replaces it.
    rig = RepeatRig()
    rig.held.press("grow-width")
    rig.complete(0)
    rig.held.release("shrink-width")
    rig.fire(0)
    #expect(rig.steps == ["grow-width", "grow-width"])
    rig.held.press("shrink-width")
    rig.complete(1)  // the old key's second step finishes late: no timer for it
    #expect(rig.timers.count == 1)
    rig.fire(0)
    #expect(rig.steps == ["grow-width", "grow-width", "shrink-width"])
    rig.complete(2)
    rig.held.release("grow-width")  // the old key's release no longer matters
    rig.fire(1)
    #expect(rig.steps.last == "shrink-width" && rig.steps.count == 4)

    // Unregistration, recording, permission loss and quit all call stop.
    rig = RepeatRig()
    rig.held.press("grow-width")
    rig.complete(0)
    rig.held.stop()
    rig.fire(0)
    #expect(rig.steps.count == 1)
  }
}
