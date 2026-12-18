import BallastCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
  let controller: Controller
  private enum Pane: String {
    case general, spaces
    case windows = "gaps"
    case layouts, rules, shortcuts
  }
  @AppStorage("settingsPane") private var pane = Pane.spaces

  var body: some View {
    TabView(selection: $pane) {
      Tab("General", systemImage: "gearshape", value: .general) {
        GeneralSettings(controller: controller)
      }
      Tab("Spaces", systemImage: "square.grid.2x2", value: .spaces) {
        SpaceSettings(controller: controller)
      }
      Tab("Windows", systemImage: "macwindow", value: .windows) {
        WindowSettings(controller: controller)
      }
      Tab("Layouts", systemImage: "rectangle.split.3x1", value: .layouts) {
        LayoutSettings(config: controller.config, edit: controller.edit)
      }
      Tab("App Rules", systemImage: "app.badge", value: .rules) {
        RuleSettings(
          config: controller.config, edit: controller.edit, loadWindows: controller.ruleWindows)
      }
      Tab("Shortcuts", systemImage: "keyboard", value: .shortcuts) {
        ShortcutSettings(controller: controller)
      }
    }
    .formStyle(.grouped)
    .scrollIndicators(.never, axes: .vertical)
    .background(SettingsChrome())
    .frame(minWidth: 700, idealWidth: 740, maxWidth: 760, minHeight: 510, idealHeight: 540)
    .safeAreaInset(edge: .bottom) {
      if let error = controller.settingsStatus.error {
        Label(error, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.red)
          .padding()
      } else if let warning = controller.configWarning {
        Label(warning, systemImage: "exclamationmark.triangle")
          .padding()
      }
    }
    .alert(
      "The configuration file changed",
      isPresented: Binding(get: { controller.heldEdit != nil }, set: { _ in })
    ) {
      Button("Reload File", role: .cancel) { controller.resolveHeldEdit(keep: false) }
      Button("Keep My Change") { controller.resolveHeldEdit(keep: true) }
    } message: {
      Text(
        "Someone edited config.json outside Settings. Reload the file to discard your change, "
          + "or keep your change and apply it to the updated file.")
    }
  }
}

extension View {
  /// Save after 300 ms without a change or held input, and flush on disappearance.
  /// `save` must do nothing when there is nothing pending.
  func saveWhenSettled(
    _ pending: (some Equatable)?, adjustment: SettingsAdjustment? = nil,
    save: @escaping () -> Void
  ) -> some View {
    // Mouse release commits synchronously. Never schedule a second save for the drag.
    let timed = adjustment?.dragging == true ? nil : pending
    let waiting = timed != nil
    return task(id: timed) {
      guard waiting else { return }
      repeat {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
      } while adjustment?.isHeld() == true
      save()
    }
    .onAppear { adjustment?.start() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
      adjustment?.reset()
    }
    .onDisappear {
      adjustment?.stop()
      save()
    }
  }
}

/// The Settings toolbar's separator is visible only while the window is key.
private struct SettingsChrome: NSViewRepresentable {
  final class Attachment: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.titlebarSeparatorStyle = .none
    }
  }

  func makeNSView(context: Context) -> Attachment { Attachment() }
  func updateNSView(_ view: Attachment, context: Context) {}
}

private struct SpaceSettings: View {
  let controller: Controller
  @State private var picked: DisplaySetup?
  @State private var removing: SpaceID?
  @State private var adjustment = SettingsAdjustment()

  private var setup: DisplaySetup {
    picked ?? controller.liveSetup ?? DisplaySetup.common[0]
  }

  /// The four common setups, then any other saved or live one.
  private var setups: [DisplaySetup] {
    let extra = controller.config.setups.map(\.setup) + [controller.liveSetup].compactMap { $0 }
    return extra.reduce(into: DisplaySetup.common) { all, s in
      if !all.contains(s) { all.append(s) }
    }
  }

  var body: some View {
    let config = controller.config
    let resolution = config.resolution(for: setup)
    let isLive = setup == controller.liveSetup
    Form {
      Section {
        Picker(selection: Binding(get: { setup }, set: { picked = $0 })) {
          ForEach(setups, id: \.self) { s in
            Text(s == controller.liveSetup ? "\(s.title) (Connected)" : s.title).tag(s)
          }
        } label: {
          Label("Display setup", systemImage: setup.hasBuiltIn ? "laptopcomputer" : "display")
        }
      } footer: {
        Text(
          isLive
            ? "Display and layout changes apply immediately."
            : "Ballast will use these displays and layouts the next time you connect this setup.")
      }
      Section {
        Picker(
          "Bar placement",
          selection: Binding(
            get: { controller.config.barPlacement },
            set: { new in controller.edit { $0.barPlacement = new } })
        ) {
          Text("Centered").tag(Configuration.BarPlacement.centered)
          Text("Edges").tag(Configuration.BarPlacement.edges)
        }
        .pickerStyle(.segmented)
        Toggle(
          isOn: Binding(
            get: { controller.config.barAutoHide },
            set: { new in controller.edit { $0.barAutoHide = new } })
        ) {
          Text("Automatically hide and show bars")
          Text("Move the pointer over the menu bar directly above the bars to show them.")
        }
        let range = Configuration.barTintRange
        let percent = "\(controller.barTint)%"
        LabeledContent("Bar tint") {
          HStack {
            Slider(
              value: Binding(
                get: { Double(controller.barTint) },
                set: { controller.barTintPreview = Int($0.rounded()) }),
              in: Double(range.lowerBound)...Double(range.upperBound),
              step: 1,
              onEditingChanged: { editing in
                adjustment.sliderEditing(editing, save: saveTint)
              }
            )
            .frame(width: 200)
            .accessibilityLabel("Bar tint")
            .accessibilityValue(percent)
            Text(percent)
              .monospacedDigit().frame(width: 40, alignment: .trailing)
          }
        }
        BarTintColorControl(controller: controller)
      } header: {
        Text("Space & App Bars")
      } footer: {
        Text(
          "Automatic tints black in Dark Mode and white in Light Mode. Accent follows System Settings. Bar tint sets the strength for every color."
        )
      }
      Section {
        HStack(spacing: 12) {
          Text("Name").padding(.leading, 38).frame(maxWidth: .infinity, alignment: .leading)
          Text("Display").frame(width: 200, alignment: .leading)
          Text("Saved layout").frame(width: 116, alignment: .leading)
          Color.clear.frame(width: 32, height: 1)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        ForEach(Array(zip(config.spaceOrder, config.spaces)), id: \.0) { id, space in
          SpaceRow(
            controller: controller, id: id, name: space.name, setup: setup,
            resolved: resolution.spaces[id],
            unsaved: isLive ? controller.unsavedLayout(of: id) : nil,
            unsavedDisplay: isLive ? controller.unsavedDisplay(of: id) : nil,
            changed: isLive && controller.hasUnsavedChanges(of: id),
            remove: { removing = id })
        }
        Button("Add Space", systemImage: "plus") {
          controller.edit { try $0.addSpace() }
        }
      } header: {
        Text("Spaces")
      } footer: {
        Text("Drag a handle to reorder Spaces. Names and order apply to all display setups.")
      }
    }
    .saveWhenSettled(controller.barTintPreview, adjustment: adjustment, save: saveTint)
    .sheet(item: $removing) { id in RemoveSpaceSheet(controller: controller, space: id) }
  }

  private func saveTint() {
    guard let tint = controller.barTintPreview else { return }
    controller.barTintPreview = nil
    if tint != controller.config.barTint { controller.edit { $0.barTint = tint } }
  }
}

/// Picks the bars' tint color. A custom color previews live and is written once it settles.
private struct BarTintColorControl: View {
  let controller: Controller
  /// The last custom color, so switching back to Custom restores it.
  @State private var remembered = "#3478F6"

  private enum Mode { case automatic, accent, custom }

  private var mode: Mode {
    switch controller.config.barTintColor {
    case nil: .automatic
    case Configuration.accentTint: .accent
    default: .custom
    }
  }

  var body: some View {
    LabeledContent("Tint color") {
      HStack {
        Picker("Tint color", selection: Binding(get: { mode }, set: select)) {
          Text("Automatic").tag(Mode.automatic)
          Text("Accent").tag(Mode.accent)
          Text("Custom").tag(Mode.custom)
        }
        .labelsHidden().fixedSize()
        if mode == .custom {
          ColorPicker(
            "Custom tint color",
            selection: Binding(
              get: {
                Color(
                  nsColor: controller.barTintColor.flatMap { NSColor(hex: $0) }
                    ?? NSColor(hex: remembered) ?? .controlAccentColor)
              },
              set: { controller.barTintColorPreview = WindowSettings.hex($0) }),
            supportsOpacity: false
          )
          .labelsHidden()
        }
      }
    }
    .saveWhenSettled(controller.barTintColorPreview, save: commit)
    .onChange(of: controller.config.barTintColor, initial: true) {
      if let color = controller.config.barTintColor, color != Configuration.accentTint {
        remembered = color
      }
    }
  }

  private func select(_ new: Mode) {
    controller.barTintColorPreview = nil
    controller.edit {
      switch new {
      case .automatic: $0.barTintColor = nil
      case .accent: $0.barTintColor = Configuration.accentTint
      case .custom: $0.barTintColor = remembered
      }
    }
  }

  private func commit() {
    guard let hex = controller.barTintColorPreview else { return }
    controller.barTintColorPreview = nil
    if hex != controller.config.barTintColor { controller.edit { $0.barTintColor = hex } }
  }
}

private struct SpaceDrag: Codable, Transferable {
  let spaceID: UInt64

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .json).visibility(.ownProcess)
  }
}

private struct SpaceRow: View {
  let controller: Controller
  let id: SpaceID
  let name: String
  let setup: DisplaySetup
  let resolved: ResolvedSpace?
  let unsaved: LayoutName?
  let unsavedDisplay: ScreenRole?
  let changed: Bool
  let remove: () -> Void
  @State private var draft = ""
  @State private var targeted = false
  @FocusState private var editing: Bool

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "line.3.horizontal")
        .foregroundStyle(.secondary)
        .frame(width: 26, height: 26)
        .contentShape(.rect)
        .draggable(SpaceDrag(spaceID: id.rawValue)) {
          Label(name, systemImage: "line.3.horizontal").padding(8)
        }
        .help("Drag to reorder \(name)")
        .accessibilityLabel("Reorder \(name)")
        .accessibilityAdjustableAction { direction in
          move(direction == .increment ? 1 : -1)
        }
        .contextMenu {
          Button("Move Up") { move(-1) }.disabled(controller.config.spaces.first?.id == id.rawValue)
          Button("Move Down") { move(1) }.disabled(controller.config.spaces.last?.id == id.rawValue)
        }
      TextField("Name of \(name)", text: $draft)
        .textFieldStyle(.roundedBorder)
        .labelsHidden()
        .focused($editing)
        .onSubmit(commit)
        .onChange(of: editing) { if !editing { commit() } }
        .onAppear { draft = name }
        .onChange(of: name) { draft = name }
        .frame(minWidth: 120, maxWidth: .infinity)
      if let resolved {
        if resolved.isFallback {
          // Unmapped (or its display is missing): picking a display is the explicit assignment,
          // and works on a single-display setup where the shown default is not a choice.
          Menu("Choose display") {
            ForEach(setup.roles, id: \.self) { role in
              Button(setup.title(of: role)) {
                controller.edit { [setup] in try $0.assign(\.role, role, to: id, in: setup) }
              }
            }
          }
          .frame(width: 200, alignment: .leading)
          .accessibilityLabel("Choose display for \(name)")
          .help("Choose a display before saving a layout for \(name).")
        } else {
          Picker("Display for \(name)", selection: binding(\.role, resolved)) {
            ForEach(setup.roles, id: \.self) { Text(setup.title(of: $0)).tag($0) }
          }
          .labelsHidden()
          .frame(width: 200, alignment: .leading)
        }
        Picker("Saved layout for \(name)", selection: binding(\.layout, resolved)) {
          ForEach(LayoutName.all, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .disabled(resolved.isFallback)
        .frame(width: 116, alignment: .leading)
      }
      Button("Remove", systemImage: "minus.circle", action: remove)
        .labelStyle(.iconOnly)
        .frame(width: 32)
        .disabled(controller.config.spaces.count == 1 && controller.stranded == nil)
        .accessibilityLabel("Remove \(name)…")
        .help("Remove Space…")
    }
    .contentShape(.rect)
    .background(.tint.opacity(targeted ? 0.15 : 0), in: .rect(cornerRadius: 6))
    .dropDestination(for: SpaceDrag.self) { items, _ in
      let order = controller.config.spaceOrder
      guard let item = items.first,
        let source = order.first(where: { $0.rawValue == item.spaceID }),
        source != id, let destination = order.firstIndex(of: id)
      else { return false }
      controller.edit { $0.moveSpace(source, to: destination) }
      return true
    } isTargeted: {
      targeted = $0
    }
    if changed {
      HStack {
        Label(
          "\(name) is "
            + [
              unsavedDisplay.map { "on \(setup.title(of: $0))" },
              unsaved.map { "using \($0.title)" },
            ].compactMap { $0 }.joined(separator: " and ") + " temporarily",
          systemImage: "clock"
        )
        .foregroundStyle(.secondary)
        Spacer()
        Button("Save to This Setup") { controller.perform(.saveLayout(id)) }
          .disabled(!controller.managing)
          .accessibilityLabel("Save \(name) to this setup")
      }
    }
  }

  /// A picker binding that saves the edited field for this Space in the shown setup only. A
  /// held save replays just that field over the file's assignment.
  private func binding<T>(_ field: WritableKeyPath<SpaceAssignment, T>, _ resolved: ResolvedSpace)
    -> Binding<T>
  {
    let current = SpaceAssignment(role: resolved.role, layout: resolved.layout)
    return Binding(
      get: { current[keyPath: field] },
      set: { [setup] value in
        controller.edit { try $0.assign(field, value, to: id, in: setup) }
      })
  }

  private func commit() {
    let trimmed = draft.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, trimmed != name else {
      draft = name
      return
    }
    controller.edit { try $0.renameSpace(id, to: trimmed) }
    // A held or refused rename shows the saved name again; a saved one arrives as `name`.
    draft = name
  }

  private func move(_ offset: Int) {
    let order = controller.config.spaceOrder
    guard let index = order.firstIndex(of: id), order.indices.contains(index + offset) else {
      return
    }
    controller.edit { $0.moveSpace(id, to: index + offset) }
  }
}

/// Removal always names where the Space's windows, rules and shortcuts go. While config.json
/// drops Spaces that still hold windows, it removes them too, each to a Space the file keeps
/// that someone chose explicitly.
private struct RemoveSpaceSheet: View {
  let controller: Controller
  let space: SpaceID
  @State private var picks: [SpaceID: SpaceID] = [:]
  @Environment(\.dismiss) private var dismiss

  private var selection: SpaceRemovalSelection {
    SpaceRemovalSelection(
      removing: space, running: controller.config, stranded: controller.stranded, picks: picks)
  }

  var body: some View {
    let config = controller.config
    let names = Dictionary(uniqueKeysWithValues: zip(config.spaceOrder, config.spaces.map(\.name)))
    let selection = selection
    let removing = selection.removing
    let choices = selection.choices
    let quoted = removing.map { "“\(names[$0] ?? "")”" }.joined(separator: ", ")
    return VStack(alignment: .leading, spacing: 12) {
      Text("Remove \(quoted)?").font(.headline)
      if let stranded = controller.stranded {
        let held = stranded.spaces.map { "“\($0.name)”" }.joined(separator: ", ")
        Text(
          "config.json removes \(held), which still \(stranded.spaces.count == 1 ? "holds" : "hold") "
            + "windows. Choose a Space the file keeps for each."
        )
        .foregroundStyle(.secondary)
      }
      ForEach(removing) { id in
        Picker(
          removing.count == 1
            ? "Move its windows, rules and shortcuts to"
            : "Move “\(names[id] ?? "")” windows, rules and shortcuts to",
          selection: Binding(get: { choices[id] }, set: { picks[id] = $0 })
        ) {
          if choices[id] == nil { Text("Choose a Space").tag(SpaceID?.none) }
          ForEach(selection.destinations, id: \.id) { entry in
            Text(entry.name).tag(Optional(entry.spaceID))
          }
        }
      }
      if let carried = selection.carried {
        let destination = selection.destinations.first { $0.spaceID == choices[space] }
        let to = removing.count == 1 ? destination?.name ?? "" : "the chosen Spaces"
        Text(
          removing.count == 1
            ? "Its windows move to the end of \(to)."
            : "Their windows move, in order, to the end of the chosen Spaces.")
        if !carried.rules.isEmpty {
          Text("Rules moving to \(to): \(carried.rules.joined(separator: ", ")).")
        }
        if !carried.shortcuts.isEmpty {
          Text("Shortcuts moving to \(to): \(carried.shortcuts.joined(separator: ", ")).")
        }
        if !carried.droppedShortcuts.isEmpty {
          Text(
            "Shortcuts removed because \(to) already \(removing.count == 1 ? "has" : "have") "
              + "them: \(carried.droppedShortcuts.joined(separator: ", "))."
          )
        }
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(removing.count == 1 ? "Remove Space" : "Remove Spaces", role: .destructive) {
          // Read the choices now: the Return shortcut can fire a closure built before a pick.
          let current = self.selection
          guard current.carried != nil else { return }
          controller.removeSpaces(current.choices)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(selection.carried == nil)
      }
    }
    .padding(20)
    .frame(width: 420)
  }
}

private struct ShortcutSettings: View {
  let controller: Controller
  @State private var group = Group.layouts
  @State private var confirmingRestore = false

  private enum Group: String, CaseIterable {
    case layouts = "Layouts"
    case windows = "Windows"
    case spaces = "Spaces"
    case displays = "Displays"
    case tracks = "Tracks"

    init(_ action: WindowAction) {
      switch action {
      case .setFocusedLayout, .saveFocusedLayout, .cycleLayout, .toggleMonocle, .setLayout,
        .saveLayout:
        self = .layouts
      case .focus, .focusNext, .focusPrevious, .focusWindow, .focusLast, .reorder, .swap, .exchange,
        .renameFocusedWindow, .swapMain, .resize, .toggleFloat, .toggleMaximize,
        .toggleOverview, .toggleCompare, .restoreWindowLayouts, .toggleTiling, .groupWith,
        .groupWindow, .cycleMember, .detachWindow, .ungroup, .preserve, .inspectAnchor:
        self = .windows
      case .showSpace, .showSpaceAt, .showSpaceBefore, .showSpaceAfter, .showPreviousSpace, .send,
        .sendWindow, .moveGroup, .moveFocusedGroup, .drop:
        self = .spaces
      case .focusDisplay, .sendToDisplay, .moveSpaceToDisplay:
        self = .displays
      case .groupTrack, .splitTrack, .rotateTracks:
        self = .tracks
      }
    }
  }

  var body: some View {
    let config = controller.config
    let bound = Dictionary(
      config.shortcuts.compactMap { s in KeyCombo(s.keys).map { (s.action, $0) } }
    ) { first, _ in first }
    let actions = ShortcutAction.all(spaces: config.spaces).filter { Group($0.action) == group }
    VStack(spacing: 0) {
      Picker("Shortcut category", selection: $group) {
        ForEach(Group.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .padding([.top, .horizontal], 20)
      Form {
        ForEach(actions, id: \.name) { action in
          ShortcutRow(
            controller: controller, action: action, keys: bound[action.name],
            conflict: controller.shortcutConflict(for: action.name))
        }
      }
      .id(group)
      if let error = controller.recordingError {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          .padding(.horizontal)
      }
      if let notice = controller.shortcutNotice {
        Label(notice, systemImage: "exclamationmark.triangle").padding(.horizontal)
      }
      ForEach(controller.shortcutConflicts, id: \.action) { conflict in
        Label(
          "\(controller.title(of: conflict.action)): \(conflict.detail)",
          systemImage: "exclamationmark.triangle"
        )
        .foregroundStyle(.red)
        .padding(.horizontal)
      }
      HStack {
        Text("Click a shortcut and press new keys. Esc cancels.")
          .foregroundStyle(.secondary)
        Spacer()
        Button("Restore Default Shortcuts") { confirmingRestore = true }
          .confirmationDialog("Restore the default shortcuts?", isPresented: $confirmingRestore) {
            Button("Restore Defaults", role: .destructive) { controller.restoreDefaultShortcuts() }
          } message: {
            Text(
              "Every shortcut you recorded or cleared goes back to its default key. "
                + "This can’t be undone.")
          }
      }
      .padding(16)
    }
    .onChange(of: group) { controller.record(nil) }
    .onDisappear { controller.record(nil) }
  }
}

/// One action and its key. Clicking the key records a new one; the clear button unbinds it.
/// The action stays in the menu bar menu either way. `keys` is the configured key; a
/// `conflict` says which key works instead while macOS or another app holds it.
private struct ShortcutRow: View {
  let controller: Controller
  let action: ShortcutAction
  let keys: KeyCombo?
  let conflict: ShortcutConflict?

  var body: some View {
    let recording = controller.recording == action.name
    HStack {
      VStack(alignment: .leading) {
        Text(action.title)
        if let conflict {
          Text(conflict.detail).font(.caption).foregroundStyle(.red)
        }
      }
      Spacer()
      Button {
        controller.record(recording ? nil : action.name)
      } label: {
        Label {
          Text(recording ? "Press Keys…" : keys?.symbols ?? "Record Shortcut")
        } icon: {
          if conflict != nil { Image(systemName: "exclamationmark.triangle") }
        }
        .frame(minWidth: 120)
        .foregroundStyle(recording ? Color.accentColor : .primary)
      }
      .accessibilityLabel(
        recording
          ? "Recording shortcut for \(action.title)"
          : conflict.map { "Shortcut for \(action.title): \($0.detail)" }
            ?? "Shortcut for \(action.title): \(keys?.symbols ?? "none")")
      Button("Clear", systemImage: "xmark.circle") { controller.bind(action.name, to: nil) }
        .labelStyle(.iconOnly)
        .disabled(keys == nil)
        .accessibilityLabel("Clear shortcut for \(action.title)")
        .help("Clear shortcut")
    }
  }
}
