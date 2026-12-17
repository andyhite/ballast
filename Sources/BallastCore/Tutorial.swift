import CoreGraphics

/// The interactive tutorial: a sample desktop the user practises on. Actions run through the
/// same Space model, action planner and layout engines as real windows, but only on sample
/// windows held in this value. Nothing here reaches a real window, the window observer or a
/// configuration, so finishing, skipping or replaying never changes saved Spaces.
public struct Tutorial: Equatable, Sendable {
  public enum Lesson: CaseIterable, Sendable {
    case switchSpace, changeLayout, focusWindow, moveWindow

    /// The shortcut actions the lesson can prompt, by their names in the configuration, most
    /// preferred first. Which swap can run depends on the layout and the focused window.
    public var shortcutNames: [String] {
      switch self {
      case .switchSpace: ["focus-space-next"]
      case .changeLayout: ["cycle-layout"]
      case .focusWindow: ["focus-next"]
      case .moveWindow: ["swap-left", "swap-right", "swap-up", "swap-down", "swap-main"]
      }
    }

    public var title: String {
      switch self {
      case .switchSpace: "Switch Spaces"
      case .changeLayout: "Change the layout"
      case .focusWindow: "Focus another window"
      case .moveWindow: "Move a window"
      }
    }

    public var instruction: String {
      switch self {
      case .switchSpace:
        "Each Space keeps its own windows. Show the next Space; the other one's windows step aside."
      case .changeLayout:
        "Every Space has a layout. Change this Space's layout and watch the windows rearrange."
      case .focusWindow:
        "Move focus to another window. The highlighted tile is the one your keys act on."
      case .moveWindow:
        "Swap the focused window with its neighbour. The layout keeps the new order."
      }
    }

    /// The way to do it without a key, using only the tutorial's own sample controls.
    public var alternative: String {
      switch self {
      case .switchSpace: "Or click the other sample Space's button above the preview."
      case .changeLayout: "Or choose another layout from the Layout pop-up above the preview."
      case .focusWindow: "Or click another window's name in the row below the preview."
      case .moveWindow: "Or click Move Earlier or Move Later below the preview."
      }
    }
  }

  /// The preview's screen, in points.
  public static let screen = CGRect(x: 0, y: 0, width: 440, height: 220)

  public private(set) var model: SpaceModel
  public private(set) var layouts: [SpaceID: SpaceLayoutState]
  private var working = WorkingLayouts()
  /// Frames floating windows keep, as on a real display.
  private var frames: [WindowID: CGRect] = [:]
  private let titles: [WindowID: String]
  /// Index into `Lesson.allCases`; past the end once every lesson is done or skipped.
  public private(set) var step = 0
  public private(set) var skipped: Set<Lesson> = []

  public init() {
    var model = SpaceModel(names: ["Code", "Chat"])
    let names = [["Editor", "Terminal", "Browser"], ["Messages", "Mail"]]
    var titles: [WindowID: String] = [:]
    var frames: [WindowID: CGRect] = [:]
    for (space, windows) in zip(model.spaceOrder, names) {
      for (i, name) in windows.enumerated() {
        let id = WindowID(pid: -1, number: titles.count)
        titles[id] = name
        frames[id] = CGRect(x: 20 + i * 40, y: 20 + i * 30, width: 220, height: 130)
        model.adopt(id, into: space)
      }
    }
    if let first = model.space(model.focusedSpace)?.windows.first { model.focus(first) }
    self.model = model
    self.titles = titles
    self.frames = frames
    layouts = Dictionary(
      uniqueKeysWithValues: model.spaceOrder.map {
        ($0, SpaceLayoutState(layout: Self.resolved($0, in: model).layout))
      })
  }

  // Chat starts in BSP so cycling lands on another tiling layout, where windows still swap.
  private static func resolved(_ space: SpaceID, in model: SpaceModel) -> ResolvedSpace {
    ResolvedSpace(
      role: .builtIn, layout: space == model.spaceOrder.first ? .stack : .bsp, isFallback: false)
  }

  private mutating func changeLayout(_ change: (inout WorkingLayouts, ResolvedSpace) -> Void) {
    let space = model.focusedSpace
    let resolved = Self.resolved(space, in: model)
    change(&working, resolved)
    layouts[space]?.select(working.layout(of: space, resolved: resolved))
  }

  public var lesson: Lesson? {
    Lesson.allCases.indices.contains(step) ? Lesson.allCases[step] : nil
  }

  public var isComplete: Bool { lesson == nil }

  public func title(of window: WindowID) -> String { titles[window] ?? "" }

  public var layout: LayoutName { layouts[model.focusedSpace]?.layout ?? .stack }

  /// Where the focused sample Space's windows are, on `screen`.
  public var arrangement: Arrangement {
    let space = model.space(model.focusedSpace)
    return (layouts[model.focusedSpace] ?? SpaceLayoutState())
      .arrange(input, focus: model.focusTarget, recency: space?.recency ?? [])
  }

  /// The shown sample Space's windows in order, including any its layout hides, so the
  /// window row can focus every one of them.
  public var windows: [WindowID] { model.space(model.focusedSpace)?.windows ?? [] }

  /// Moves the focused sample window `offset` places in its Space's order; nil when there is
  /// no focused window or the move would pass either end.
  public func move(by offset: Int) -> WindowAction? {
    guard let focus = model.focusTarget, let i = windows.firstIndex(of: focus),
      windows.indices.contains(i + offset)
    else { return nil }
    return .reorder(focus, to: i + offset)
  }

  private var input: LayoutInput {
    let space = model.space(model.focusedSpace)
    return LayoutInput(
      bounds: Self.screen, gap: 8, windows: space?.windows ?? [],
      floating: space?.floating ?? [], frames: frames)
  }

  /// Every sample Space shows on the one sample display.
  private var context: ActionContext {
    let order = model.spaceOrder
    return ActionContext(
      frames: arrangement.tiles + arrangement.floats,
      displays: [model.focusedSpace: Self.screen],
      resolution: SpaceResolution(
        spaces: Dictionary(
          uniqueKeysWithValues: order.map {
            (
              $0,
              ResolvedSpace(
                role: .builtIn, layout: layouts[$0]?.layout ?? .stack,
                isFallback: false)
            )
          }),
        visible: [.builtIn: model.focusedSpace], order: order),
      layout: layout)
  }

  /// Runs `action` on the sample desktop and moves to the next lesson once the current one's
  /// goal is met. Returns whether the sample changed. Saving, tiling real windows and actions
  /// naming a configured Space do nothing here.
  @discardableResult
  public mutating func perform(_ action: WindowAction) -> Bool {
    let before = self
    let space = model.focusedSpace
    switch action {
    case .setFocusedLayout(let name):
      changeLayout { $0.set(name, for: space, resolved: $1) }
    case .cycleLayout:
      changeLayout { $0.cycle(space, resolved: $1) }
    case .toggleMonocle:
      changeLayout { $0.toggleMonocle(space, resolved: $1) }
    case .toggleMaximize:
      if let window = model.focusTarget {
        layouts[space]?.toggleMaximize(window, frame: frames[window])
      }
    case .showSpace, .send, .sendWindow, .moveGroup, .drop, .setLayout, .saveLayout,
      .saveFocusedLayout,
      .restoreWindowLayouts, .toggleTiling, .groupTrack, .splitTrack, .rotateTracks,
      .moveSpaceToDisplay, .preserve, .inspectAnchor:
      return false
    default:
      let context = context
      switch WindowActions.plan(action, model: &model, context: context) {
      case .show(let id): model.focusSpace(id)
      case .resize(let window, let axis, let delta, let edge):
        var input = input
        layouts[space]?.resize(window, axis: axis, by: delta, edge: edge, in: &input)
        frames = input.frames
      case .focus(let window): layouts[space]?.focusChanged(to: window)
      case .none, .arrange, .send, .drop, .moveSpace: break
      }
    }
    guard self != before else { return false }
    if let lesson, achieved(lesson, since: before) { step += 1 }
    return true
  }

  private func achieved(_ lesson: Lesson, since before: Tutorial) -> Bool {
    switch lesson {
    case .switchSpace: model.focusedSpace != before.model.focusedSpace
    case .changeLayout: layout != before.layout
    case .focusWindow:
      model.focusedSpace == before.model.focusedSpace
        && model.focusTarget != before.model.focusTarget
    case .moveWindow:
      model.space(model.focusedSpace)?.windows != before.model.space(model.focusedSpace)?.windows
    }
  }

  /// Moves on without doing the current lesson; the sample stays as it is.
  public mutating func skipLesson() {
    guard let lesson else { return }
    skipped.insert(lesson)
    step += 1
  }

  /// Starts again from the first lesson on a fresh sample desktop.
  public mutating func replay() { self = Tutorial() }

  /// The shortcut action the guide prompts for the current lesson: the first of the lesson's
  /// actions that finishes it on the sample as it is now, preferring one with a working key.
  /// Nil when none can, as for a swap in Floating or with a single tile showing.
  public func shortcutName(
    in shortcuts: [Configuration.Shortcut], conflicts: [ShortcutConflict] = []
  ) -> String? {
    let possible = (lesson?.shortcutNames ?? []).filter { name in
      guard let action = ShortcutAction.named(name)?.action else { return false }
      var sample = self
      sample.perform(action)
      return sample.step != step
    }
    return possible.first { Self.shortcut(for: $0, in: shortcuts, conflicts: conflicts) != nil }
      ?? possible.first
  }

  /// The key that runs the shortcut action `name` now: the configured key, or while macOS or
  /// another app holds that key, the previous key that still works. Nil when no key runs it.
  public static func shortcut(
    for name: String, in shortcuts: [Configuration.Shortcut], conflicts: [ShortcutConflict] = []
  ) -> KeyCombo? {
    let configured = configuredKey(name, in: shortcuts)
    guard let refused = conflict(name, configured, conflicts) else { return configured }
    return refused.effective
  }

  /// The guide's line naming the key to press, the key the user asked for when another app
  /// holds it, or that no key runs the action. With no `name`, no shortcut action can do the
  /// lesson on the sample as it is. Shown and read aloud as is.
  public static func keyPrompt(
    for name: String?, title: String, in shortcuts: [Configuration.Shortcut],
    conflicts: [ShortcutConflict] = []
  ) -> String {
    guard let name else { return "No shortcut can do this in this layout. Use the way below." }
    let refused = conflict(name, configuredKey(name, in: shortcuts), conflicts)
    switch (shortcut(for: name, in: shortcuts, conflicts: conflicts), refused) {
    case (let key?, nil): return "Press \(key.symbols) (\(title))."
    case (let key?, let refused?): return "Press \(key.symbols) (\(title)). \(refused.detail)"
    case (nil, let refused?):
      return "\(title) has no working shortcut: \(refused.requested.symbols) is used by macOS "
        + "or another app. Set another in Settings, or use the way below."
    case (nil, nil): return "\(title) has no shortcut. Set one in Settings, or use the way below."
    }
  }

  /// The sample action a key press runs, from the keys that work now: the user's own
  /// shortcuts, with a key another app holds replaced by the previous key that still works.
  /// A key that shows a configured Space shows the sample Space at the same position; other
  /// actions naming a configured Space have no sample counterpart and run nothing.
  public static func action(
    for combo: KeyCombo, in configuration: Configuration, conflicts: [ShortcutConflict] = []
  ) -> WindowAction? {
    let shortcuts = configuration.shortcuts
    guard
      let name = conflicts.first(where: {
        $0.effective == combo && $0.requested == configuredKey($0.action, in: shortcuts)
      })?.action
        ?? shortcuts.first(where: {
          KeyCombo($0.keys) == combo && conflict($0.action, combo, conflicts) == nil
        })?.action,
      let action = ShortcutAction.named(name)?.action
    else { return nil }
    switch action {
    case .showSpace(let id):
      return configuration.spaces.firstIndex { $0.id == id.rawValue }.map { .showSpaceAt($0) }
    case .toggleOverview, .toggleCompare, .renameFocusedWindow, .send, .sendWindow, .moveGroup,
      .groupWith, .groupWindow, .cycleMember, .detachWindow, .ungroup, .moveFocusedGroup,
      .drop, .setLayout,
      .saveLayout, .moveSpaceToDisplay:
      return nil
    default: return action
    }
  }

  private static func configuredKey(_ action: String, in shortcuts: [Configuration.Shortcut])
    -> KeyCombo?
  {
    shortcuts.first { $0.action == action }.flatMap { KeyCombo($0.keys) }
  }

  /// The conflict reported for `action`'s configured key; one for a key since changed is stale.
  private static func conflict(
    _ action: String, _ configured: KeyCombo?, _ conflicts: [ShortcutConflict]
  ) -> ShortcutConflict? {
    conflicts.first { $0.action == action && $0.requested == configured }
  }
}
