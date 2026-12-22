import AppKit
import BallastCore
import BallastUpdates
import SwiftUI

/// The menu bar dropdown: problems with their next action first, then everyday actions that
/// apply right now, then Settings and Quit. Window and Space lists live in the bars.
struct BallastMenu: View {
  let controller: Controller

  var body: some View {
    Problems(controller: controller)
    if let status = controller.tiling.status {
      Note(status, "pause.circle")
      if case .paused(let kept) = controller.tiling {
        if !kept.isEmpty {
          Note("Not restored: \(kept.joined(separator: ", ")). Recovery records kept.")
          Command("Retry Restore", "arrow.clockwise") { controller.retryRestore() }
            .disabled(!controller.canToggle)
        }
        Command("Resume Tiling", "play") { controller.perform(.toggleTiling) }
          .disabled(!controller.canToggle)
      }
      Divider()
    } else if controller.managing {
      Command("Pause Tiling", "pause") { controller.perform(.toggleTiling) }
      if controller.immersive.focused == nil {
        Everyday(controller: controller)
      } else {
        SpacesMenu(controller: controller)
      }
      Divider()
    }
    Menu {
      Command("Welcome Guide…", "book") { controller.showWelcome() }
      Command("Interactive Tutorial…", "graduationcap") { controller.showTutorial() }
      Command("Diagnostic Report…", "stethoscope") { controller.showDiagnostics() }
      Command("Report an Issue…", "ladybug") { controller.reportIssue() }
    } label: {
      Label("Help", systemImage: "questionmark.circle")
    }
    Command("Check for Updates…", "arrow.triangle.2.circlepath") { controller.updates.check() }
      .disabled(!controller.updates.canCheck)
    if let message = controller.updates.status.message {
      Note(message, controller.updates.status.symbol)
    }
    SettingsButton(title: "Settings…")
    Divider()
    Button {
      controller.quit()
    } label: {
      Label("Quit Ballast", systemImage: "power")
    }
    .keyboardShortcut("q")
  }
}

/// A command with the icon that says what it does.
private struct Command: View {
  let title: String
  let symbol: String
  let action: () -> Void

  init(_ title: String, _ symbol: String, action: @escaping () -> Void) {
    self.title = title
    self.symbol = symbol
    self.action = action
  }

  var body: some View {
    Button(action: action) { Label(title, systemImage: symbol) }
  }
}

/// A command whose result is a state: the menu checks it while it holds.
private struct Choice: View {
  let title: String
  let symbol: String
  let on: Bool
  let action: () -> Void

  init(_ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void) {
    self.title = title
    self.symbol = symbol
    self.on = on
    self.action = action
  }

  var body: some View {
    Toggle(isOn: Binding(get: { on }, set: { _ in action() })) {
      Label(title, systemImage: symbol)
    }
  }
}

struct Note: View {
  let text: String
  let symbol: String

  init(_ text: String, _ symbol: String = "exclamationmark.triangle") {
    self.text = text
    self.symbol = symbol
  }

  static func status(access: ManagerState, tiling: TilingMode, commandNotice: String?) -> Note? {
    switch access {
    case .running:
      commandNotice.map { Note($0) }
    case .needsPermission:
      Note("Ballast needs Accessibility permission to arrange windows")
    case .suspended:
      if tiling == .active {
        Note("Accessibility is off: turn it back on and windows return to their Spaces")
      } else {
        Note("Accessibility is off. Turn it on to restore windows or resume tiling.")
      }
    }
  }

  var body: some View { Label(text, systemImage: symbol) }
}

/// Permission, recovery and configuration trouble, each followed by what fixes it.
private struct Problems: View {
  let controller: Controller

  private var hasProblems: Bool {
    controller.commandNotice != nil || controller.heldEdit != nil
      || controller.settingsStatus.holdReason != nil
      || controller.gate.state != .running || controller.settingsStatus.configError != nil
      || controller.configWarning != nil
      || controller.configNotice != nil || controller.update.deferral != nil
      || controller.shortcutNotice != nil
      || !controller.shortcutConflicts.isEmpty || !controller.troubles.isEmpty
  }

  var body: some View {
    if controller.heldEdit != nil {
      Note("config.json changed before your change was saved")
      Command("Keep My Change", "checkmark") { controller.resolveHeldEdit(keep: true) }
      Command("Reload File", "arrow.clockwise") { controller.resolveHeldEdit(keep: false) }
    }
    Note.status(
      access: controller.gate.state, tiling: controller.tiling,
      commandNotice: controller.commandNotice)
    if controller.gate.state != .running, let action = controller.gate.guidance.action {
      Command(action, "lock.shield") { controller.grant() }
    }
    if let reason = controller.settingsStatus.holdReason {
      Note(reason)
      Command("Reload Config", "arrow.clockwise") { controller.reload() }
      if let config = controller.lastValidConfig {
        HeldConfigurationMenu(config: config)
      }
      if controller.gate.isObserving {
        Command("Restore Hidden Windows", "eye") { controller.restoreHidden() }
        if let report = controller.report { Note(report, "info.circle") }
      }
    }
    if let deferral = controller.update.deferral {
      Note(deferral, "arrow.down.circle")
      Command("Install Update", "arrow.down.circle") { controller.retryUpdate() }
    }
    ForEach(controller.troubles, id: \.self) { Note($0) }
    if controller.managing, !controller.state.trouble.unresolved.isEmpty {
      Command("Retry Restore", "arrow.clockwise") { controller.retryRestore() }
    }
    if let error = controller.settingsStatus.configError { Note(error) }
    if let warning = controller.configWarning, warning != controller.settingsStatus.configError {
      Note(warning)
    }
    if let notice = controller.configNotice { Note(notice, "info.circle") }
    if let notice = controller.shortcutNotice { Note(notice, "exclamationmark.triangle") }
    ForEach(controller.shortcutConflicts, id: \.action) { conflict in
      Note("\(controller.title(of: conflict.action)): \(conflict.detail)")
    }
    if !controller.shortcutConflicts.isEmpty {
      SettingsButton(title: "Choose Another Key in Settings…", shortcut: false)
    }
    if hasProblems { Divider() }
  }
}

/// The file's settings, not live window commands or registered keys.
private struct HeldConfigurationMenu: View {
  let config: Configuration

  var body: some View {
    Menu("Last Valid Configuration") {
      Section("Spaces") {
        ForEach(config.spaces, id: \.id) { space in
          Text("\(space.name) (ID \(space.id))")
        }
      }
      Section("App Rules") {
        if config.appRules.isEmpty { Text("No app rules") }
        ForEach(config.appRules) { rule in
          let summary = RuleLabels.summary(rule, in: config)
          Text(WindowSummary.menuText(summary)).accessibilityLabel(summary)
        }
      }
      Section("Shortcuts") {
        if config.shortcuts.isEmpty { Text("No shortcuts") }
        let actions = ShortcutAction.all(spaces: config.spaces)
        ForEach(config.shortcuts, id: \.action) { binding in
          let title = actions.first { $0.name == binding.action }?.title ?? binding.action
          Text("\(title): \(KeyCombo(binding.keys)?.symbols ?? binding.keys)")
        }
      }
    }
  }
}

private struct Everyday: View {
  let controller: Controller

  var body: some View {
    let spaces = controller.state.spaces
    Command("Overview", "rectangle.grid.2x2") { controller.perform(.toggleOverview) }
    Command("Compare Windows", "rectangle.split.2x1") { controller.perform(.toggleCompare) }
    if let comparison = controller.state.comparison, let id = comparison.id,
      case .active(_, _, let split) = comparison.phase
    {
      Command("Move Divider Left", "arrow.left.to.line") {
        controller.resizeComparison(by: -CompareDivider.step, id: id)
      }
      .disabled(split.dividerX <= split.dividerXRange.lowerBound)
      Command("Move Divider Right", "arrow.right.to.line") {
        controller.resizeComparison(by: CompareDivider.step, id: id)
      }
      .disabled(split.dividerX >= split.dividerXRange.upperBound)
    }
    SpacesMenu(controller: controller)
    if let space = spaces.first(where: \.focused) {
      LayoutMenu(controller: controller, space: space)
    }
    if let menu = WindowMenu(spaces: spaces, windows: controller.state.windows) {
      WindowMenuItems(controller: controller, menu: menu)
    }
    Command("Restore Window Layouts", "arrow.counterclockwise") {
      controller.perform(.restoreWindowLayouts)
    }
  }
}

private struct SpacesMenu: View {
  let controller: Controller

  var body: some View {
    Menu {
      ForEach(controller.state.spaces) { space in
        let covered = space.screen.flatMap(controller.immersive.covering) != nil
        Choice("Show \(space.name)", "rectangle.on.rectangle", on: space.shown && !covered) {
          controller.perform(.showSpace(space.id))
        }
      }
      ForEach(controller.immersive.entries) { game in
        Choice("Show \(game.name)", "gamecontroller", on: game.visible) {
          controller.showGame(game.id)
        }
      }
      Divider()
      Command("Previous Space", "arrow.left") { controller.perform(.showSpaceBefore) }
      Command("Next Space", "arrow.right") { controller.perform(.showSpaceAfter) }
      Command("Last Used Space", "arrow.uturn.backward") {
        controller.perform(.showPreviousSpace)
      }
      if WindowMenu.hasMultipleDisplays(controller.state.spaces) {
        Divider()
        Menu {
          ForEach(Heading.allCases, id: \.self) { heading in
            Command("Display \(heading.title)", heading.symbol) {
              controller.perform(.focusDisplay(heading))
            }
          }
        } label: {
          Label("Go to Display", systemImage: "display")
        }
        Menu {
          ForEach(Heading.allCases, id: \.self) { heading in
            Command("Display \(heading.title)", heading.symbol) {
              controller.perform(.moveSpaceToDisplay(heading))
            }
          }
        } label: {
          Label("Move Space to Display", systemImage: "rectangle.portrait.arrowtriangle.2.outward")
        }
      }
    } label: {
      Label("Spaces", systemImage: "rectangle.3.group")
    }
  }
}

private struct LayoutMenu: View {
  let controller: Controller
  let space: SpaceSummary

  var body: some View {
    Menu {
      ForEach(LayoutName.all, id: \.self) { layout in
        Choice(layout.title, layout.symbol, on: space.layout == layout) {
          controller.perform(.setLayout(layout, for: space.id))
        }
      }
      if space.layout == .monocle {
        Divider()
        Command("Leave Monocle", "arrow.uturn.backward") { controller.perform(.toggleMonocle) }
      }
      if controller.hasUnsavedChanges(of: space.id) {
        Divider()
        Command("Save to This Setup", "square.and.arrow.down") {
          controller.perform(.saveLayout(space.id))
        }
      }
    } label: {
      Label("Layout for \(space.name)", systemImage: "rectangle.split.2x2")
    }
  }
}

private struct WindowMenuItems: View {
  let controller: Controller
  let menu: WindowMenu

  var body: some View {
    Menu {
      Command(menu.floatTitle, menu.window.floating ? "square.split.2x1" : "macwindow.on.rectangle")
      { controller.perform(.toggleFloat) }
      Command(
        menu.maximizeTitle,
        menu.window.maximized
          ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
      ) { controller.perform(.toggleMaximize) }
      WindowNameCommands(
        window: menu.window, rename: controller.renameWindow, clear: controller.clearNickname)
      Menu("Anchor") { AnchorCommands(window: menu.window, perform: controller.perform) }
      StackCommands(window: menu.window, state: controller.state, perform: controller.perform)
      Divider()
      resize
      if menu.showsSwap { swap }
      if menu.showsSwapMain {
        Command("Swap with Main", "rectangle.split.2x1") {
          controller.perform(.swapMain)
        }
      }
      focus
      if menu.showsTrack { track }
      if !menu.sendTargets.isEmpty || menu.multipleDisplays {
        Divider()
        send
      }
    } label: {
      Label(menu.title, systemImage: "macwindow")
    }
    .help(menu.window.label)
    .accessibilityLabel("Focused Window, \(menu.window.label)")
  }

  private var resize: some View {
    Menu {
      let step = WindowActions.resizeStep
      Command("Wider", "arrow.left.and.right") { controller.perform(.resize(.columns, by: step)) }
      Command("Narrower", "arrow.right.and.line.vertical.and.arrow.left") {
        controller.perform(.resize(.columns, by: -step))
      }
      Command("Taller", "arrow.up.and.down") { controller.perform(.resize(.rows, by: step)) }
      Command("Shorter", "arrow.down.and.line.horizontal.and.arrow.up") {
        controller.perform(.resize(.rows, by: -step))
      }
    } label: {
      Label("Resize", systemImage: "aspectratio")
    }
  }

  private var swap: some View {
    Menu {
      ForEach(Heading.allCases, id: \.self) { heading in
        Command("Swap \(heading.title)", heading.symbol) { controller.perform(.swap(heading)) }
      }
    } label: {
      Label("Swap Places", systemImage: "arrow.left.arrow.right")
    }
  }

  private var focus: some View {
    Menu {
      ForEach(Heading.allCases, id: \.self) { heading in
        Command("Focus \(heading.title)", heading.symbol) { controller.perform(.focus(heading)) }
      }
      Divider()
      Command("Next Window", "chevron.right") { controller.perform(.focusNext) }
      Command("Previous Window", "chevron.left") { controller.perform(.focusPrevious) }
      Command("Last Focused Window", "arrow.uturn.backward") { controller.perform(.focusLast) }
    } label: {
      Label("Focus Another Window", systemImage: "scope")
    }
  }

  private var track: some View {
    Menu {
      Command("Group with Previous Track", "arrow.left.to.line") {
        controller.perform(.groupTrack(.previous))
      }
      Command("Group with Next Track", "arrow.right.to.line") {
        controller.perform(.groupTrack(.next))
      }
      Command("Split Out of Track", "rectangle.split.1x2") { controller.perform(.splitTrack) }
      Command("Rotate Tracks", "rotate.right") { controller.perform(.rotateTracks) }
    } label: {
      Label("Tracks", systemImage: "rectangle.split.3x1")
    }
  }

  @ViewBuilder private var send: some View {
    if !menu.sendTargets.isEmpty {
      Menu {
        ForEach(menu.sendTargets) { space in
          Command("Send to \(space.name)", "arrow.right.square") {
            controller.perform(.send(to: space.id, follow: false))
          }
        }
      } label: {
        Label("Send to Space", systemImage: "arrow.right.square")
      }
      Menu {
        ForEach(menu.sendTargets) { space in
          Command("Send to \(space.name) and Follow", "arrow.right.circle") {
            controller.perform(.send(to: space.id, follow: true))
          }
        }
      } label: {
        Label("Send to Space and Follow", systemImage: "arrow.right.circle")
      }
    }
    if menu.multipleDisplays {
      Menu {
        ForEach(Heading.allCases, id: \.self) { heading in
          Command("Send \(heading.title)", heading.symbol) {
            controller.perform(.sendToDisplay(heading, follow: false))
          }
        }
      } label: {
        Label("Send to Display", systemImage: "display")
      }
      Menu {
        ForEach(Heading.allCases, id: \.self) { heading in
          Command("Send \(heading.title) and Follow", heading.symbol) {
            controller.perform(.sendToDisplay(heading, follow: true))
          }
        }
      } label: {
        Label("Send to Display and Follow", systemImage: "display.and.arrow.down")
      }
    }
  }
}

struct AnchorCommands: View {
  let window: WindowSummary
  let perform: (WindowAction) -> Void

  var body: some View {
    if let status = AnchorStatus(window) {
      ForEach(status.lines, id: \.self) { line in Text(line) }
      Divider()
    }
    ForEach(AnchorChoice.choices(for: window), id: \.title) { choice in
      if choice.selected {
        Toggle(choice.title, isOn: .constant(true)).disabled(true)
      } else {
        Button(choice.title) {
          if let action = choice.action { perform(action) }
        }
        .disabled(choice.action == nil)
      }
    }
  }
}

/// Parked members still have frames. User-minimized members do not.
struct StackAvailability {
  private let windows: [WindowSummary]
  private let ready: Set<WindowID>
  private var targets: Set<WindowID> = []

  init(_ state: ObserverState, in space: SpaceID) {
    let tiled = state.spaces.contains { $0.id == space && $0.shown && $0.layout != .floating }
    windows = tiled ? state.windows.filter { $0.space == space } : []
    ready = Set(windows.lazy.filter { $0.listed && $0.inLayout && !$0.floating }.map(\.id))
    // Joining, ungrouping and moving a whole stack require every member.
    for window in windows where ready.contains(window.id) {
      if let stack = window.stack {
        if stack.active == window.id && stack.members.allSatisfy(ready.contains) {
          targets.formUnion(stack.members)
        }
      } else {
        targets.insert(window.id)
      }
    }
  }

  func canEditStack(_ window: WindowSummary) -> Bool {
    window.stack != nil && targets.contains(window.id)
  }

  func canCycle(_ window: WindowSummary, _ direction: StackGroup.Direction) -> Bool {
    guard let stack = window.stack, ready.contains(window.id) else { return false }
    guard let next = stack.member(direction) else { return false }
    return ready.contains(next)
  }

  /// Leaving a stack only needs the member that will occupy its tile.
  func canSeparate(_ window: WindowSummary) -> Bool {
    guard ready.contains(window.id) else { return false }
    guard let stack = window.stack else { return true }
    if stack.active == window.id { return canCycle(window, .next) }
    return ready.contains(stack.active)
  }

  func offersCommands(for window: WindowSummary) -> Bool {
    if window.stack == nil { return targets.contains(window.id) && targets.count > 1 }
    return canSeparate(window) || canCycle(window, .previous) || canCycle(window, .next)
  }

  /// Number duplicates before filtering, so excluding the source never renumbers its peers.
  func groupTargets(for window: WindowSummary) -> [BarWindow] {
    guard !targets.isEmpty, canSeparate(window) else { return [] }
    let sourceTile = window.stack?.active ?? window.id
    return SpaceBar.labeled(windows).filter {
      targets.contains($0.id) && ($0.window.stack?.active ?? $0.id) != sourceTile
    }
  }
}

extension ObserverState {
  func groupTargets(for window: WindowSummary) -> [BarWindow] {
    StackAvailability(self, in: window.space).groupTargets(for: window)
  }
}

/// Shared by the focused window, App Bar icons and compact Windows menu.
struct StackCommands: View {
  let window: WindowSummary
  let state: ObserverState
  let perform: (WindowAction) -> Void

  var body: some View {
    let availability = StackAvailability(state, in: window.space)
    let choices = availability.groupTargets(for: window)
    if !choices.isEmpty {
      Menu("Group With…", systemImage: "square.stack") {
        ForEach(choices) { choice in
          Button(WindowSummary.menuText(choice.label)) {
            perform(.groupWindow(window.id, with: choice.id))
          }
          .accessibilityLabel(choice.label)
        }
      }
    }
    if availability.canCycle(window, .previous) {
      Command("Previous Group Member", "chevron.backward") {
        perform(.cycleMember(window.id, .previous))
      }
    }
    if availability.canCycle(window, .next) {
      Command("Next Group Member", "chevron.forward") {
        perform(.cycleMember(window.id, .next))
      }
    }
    if window.stack != nil && availability.canSeparate(window) {
      Command("Detach Window", "rectangle.portrait.on.rectangle.portrait") {
        perform(.detachWindow(window.id))
      }
    }
    if availability.canEditStack(window) {
      Command("Ungroup", "square.grid.2x2") { perform(.ungroup(window.id)) }
      let destinations = state.spaces.filter { $0.id != window.space && $0.screen != nil }
      if !destinations.isEmpty {
        Menu("Move Group", systemImage: "rectangle.stack") {
          ForEach(destinations) { space in
            Button(space.name) { perform(.moveGroup(window.id, to: space.id)) }
          }
        }
      }
    }
  }
}

extension Heading {
  fileprivate var symbol: String {
    switch self {
    case .left: "arrow.left"
    case .right: "arrow.right"
    case .up: "arrow.up"
    case .down: "arrow.down"
    }
  }
}

extension LayoutName {
  /// One icon per layout, drawn as the arrangement it makes.
  fileprivate var symbol: String {
    switch self {
    case .stack: "rectangle.lefthalf.inset.filled"
    case .floating: "macwindow.on.rectangle"
    case .monocle: "rectangle.inset.filled"
    case .bsp: "square.split.2x2"
    case .grid: "square.grid.3x3"
    case .track: "rectangle.split.1x2"
    case .scrolling: "rectangle.split.3x1"
    default: "rectangle"
    }
  }
}

/// Opens the Settings window and brings it forward; a menu bar app is not active by itself.
struct SettingsButton: View {
  @Environment(\.openSettings) private var openSettings
  let title: String
  var shortcut = true

  var body: some View {
    let button = Button {
      NSApp.activate()
      openSettings()
    } label: {
      Label(title, systemImage: "gearshape")
    }
    if shortcut { button.keyboardShortcut(",") } else { button }
  }
}
