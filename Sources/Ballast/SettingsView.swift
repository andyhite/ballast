import BallastCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
  let controller: Controller
  private enum Pane: String {
    case spaces
    case windows = "gaps"
    case layouts, rules, shortcuts
  }
  @AppStorage("settingsPane") private var pane = Pane.spaces

  var body: some View {
    TabView(selection: $pane) {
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
        RuleSettings(controller: controller)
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
      if let error = controller.configError {
        Label(error, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.red)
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
            remove: { removing = id })
        }
        Button("Add Space", systemImage: "plus") {
          controller.edit { $0.addSpace() }
        }
      } header: {
        Text("Spaces")
      } footer: {
        Text("Drag a handle to reorder Spaces. Names and order apply to all display setups.")
      }
    }
    .sheet(item: $removing) { id in RemoveSpaceSheet(controller: controller, space: id) }
  }
}

private struct RuleSettings: View {
  let controller: Controller
  @State private var newRule = ""

  var body: some View {
    let rules = controller.config.appRules
    Form {
      Section {
        HStack {
          TextField("Bundle identifier", text: $newRule, prompt: Text("com.apple.mail"))
            .textFieldStyle(.roundedBorder)
            .onSubmit(addRule)
          Button("Add Rule", systemImage: "plus", action: addRule)
            .disabled(newRule.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      } header: {
        Text("New Rule")
      } footer: {
        Text("Rules apply to new windows. Moving a window yourself overrides its rule.")
      }
      if rules.isEmpty {
        ContentUnavailableView(
          "No App Rules", systemImage: "app.badge",
          description: Text("Choose where new windows open and whether they tile or float.")
        )
        .frame(maxWidth: .infinity)
      } else {
        Section("App Rules") {
          ForEach(rules, id: \.bundleID) { rule in
            RuleRow(controller: controller, rule: rule)
          }
        }
      }
    }
  }

  private func addRule() {
    let bundleID = newRule.trimmingCharacters(in: .whitespaces)
    guard !bundleID.isEmpty else { return }
    controller.edit { $0.setRule(.init(bundleID: bundleID, policy: .tile)) }
    newRule = ""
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
        Picker("Display for \(name)", selection: binding(\.role, resolved)) {
          ForEach(setup.roles, id: \.self) { Text(setup.title(of: $0)).tag($0) }
        }
        .labelsHidden()
        .frame(width: 200, alignment: .leading)
        Picker("Saved layout for \(name)", selection: binding(\.layout, resolved)) {
          ForEach(LayoutName.all, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .frame(width: 116, alignment: .leading)
      }
      Button("Remove", systemImage: "minus.circle", action: remove)
        .labelStyle(.iconOnly)
        .frame(width: 32)
        .disabled(controller.config.spaces.count == 1)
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
    if let unsaved {
      HStack {
        Label("\(name) is using \(unsaved.title) temporarily", systemImage: "clock")
          .foregroundStyle(.secondary)
        Spacer()
        Button("Save to This Setup") { controller.perform(.saveLayout(id)) }
          .accessibilityLabel("Save \(unsaved.title) layout of \(name) to this setup")
      }
    }
  }

  /// A picker binding that saves the edited field for this Space in the shown setup only.
  private func binding<T>(_ field: WritableKeyPath<SpaceAssignment, T>, _ resolved: ResolvedSpace)
    -> Binding<T>
  {
    let current = SpaceAssignment(role: resolved.role, layout: resolved.layout)
    return Binding(
      get: { current[keyPath: field] },
      set: { value in
        var next = current
        next[keyPath: field] = value
        controller.edit { $0.assign(next, to: id, in: setup) }
      })
  }

  private func commit() {
    let trimmed = draft.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, trimmed != name else {
      draft = name
      return
    }
    controller.edit { $0.renameSpace(id, to: trimmed) }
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

/// One app rule: where its new windows go and whether they tile, float or are left alone.
private struct RuleRow: View {
  let controller: Controller
  let rule: Configuration.AppRule

  var body: some View {
    let config = controller.config
    HStack {
      Text(rule.bundleID)
        .textSelection(.enabled)
        .lineLimit(2)
        .help(rule.bundleID)
      Spacer()
      Picker("Space for \(rule.bundleID)", selection: field(\.space)) {
        Text("Focused Space").tag(UInt64?.none)
        ForEach(config.spaces, id: \.id) { Text($0.name).tag(UInt64?.some($0.id)) }
      }
      .labelsHidden()
      .frame(width: 180)
      .disabled(rule.policy == .ignore)
      Picker("Policy for \(rule.bundleID)", selection: field(\.policy)) {
        Text("Tile").tag(Configuration.AppRule.Policy.tile)
        Text("Float").tag(Configuration.AppRule.Policy.float)
        Text("Ignore").tag(Configuration.AppRule.Policy.ignore)
      }
      .labelsHidden()
      .frame(width: 100)
      Button("Remove", systemImage: "minus.circle") {
        controller.edit { $0.removeRule(bundleID: rule.bundleID) }
      }
      .labelStyle(.iconOnly)
      .accessibilityLabel("Remove rule for \(rule.bundleID)")
      .help("Remove rule")
    }
  }

  private func field<T>(_ path: WritableKeyPath<Configuration.AppRule, T>) -> Binding<T> {
    Binding(
      get: { rule[keyPath: path] },
      set: { value in
        var next = rule
        next[keyPath: path] = value
        controller.edit { $0.setRule(next) }
      })
  }
}

/// Removal always names where the Space's windows, rules and shortcuts go.
private struct RemoveSpaceSheet: View {
  let controller: Controller
  let space: SpaceID
  @State private var destination: SpaceID?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let config = controller.config
    let names = Dictionary(uniqueKeysWithValues: zip(config.spaceOrder, config.spaces.map(\.name)))
    let others = config.spaceOrder.filter { $0 != space }
    let target = destination ?? others.first
    var preview = config
    let carried = target.flatMap { try? preview.removeSpace(space, into: $0) }
    return VStack(alignment: .leading, spacing: 12) {
      Text("Remove “\(names[space] ?? "")”?").font(.headline)
      Picker(
        "Move its windows, rules and shortcuts to",
        selection: Binding(get: { target }, set: { destination = $0 })
      ) {
        ForEach(others) { Text(names[$0] ?? "").tag(Optional($0)) }
      }
      if let target, let carried {
        let to = names[target] ?? ""
        Text("Its windows move to the end of \(to).")
        if !carried.rules.isEmpty {
          Text("Rules moving to \(to): \(carried.rules.joined(separator: ", ")).")
        }
        if !carried.shortcuts.isEmpty {
          Text("Shortcuts moving to \(to): \(carried.shortcuts.joined(separator: ", ")).")
        }
        if !carried.droppedShortcuts.isEmpty {
          Text(
            "Shortcuts removed because \(to) already has them: "
              + "\(carried.droppedShortcuts.joined(separator: ", "))."
          )
        }
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("Remove Space", role: .destructive) {
          // Read the choice now: the Return shortcut can fire a closure built before the pick.
          if let into = destination ?? controller.config.spaceOrder.first(where: { $0 != space }) {
            controller.removeSpace(space, into: into)
          }
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(target == nil)
      }
    }
    .padding(20)
    .frame(width: 420)
  }
}

private struct ShortcutSettings: View {
  let controller: Controller
  @State private var group = Group.layouts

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
      case .focus, .focusNext, .focusPrevious, .focusWindow, .reorder, .swap, .resize,
        .toggleFloat, .toggleMaximize, .tile, .showAll:
        self = .windows
      case .showSpace, .showSpaceAt, .showSpaceBefore, .showSpaceAfter, .showPreviousSpace, .send:
        self = .spaces
      case .focusDisplay, .sendToDisplay:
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
          ShortcutRow(controller: controller, action: action, keys: bound[action.name])
        }
      }
      .id(group)
      if let error = controller.recordingError ?? controller.shortcutError {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          .padding(.horizontal)
      }
      HStack {
        Text("Click a shortcut and press new keys. Esc cancels.")
          .foregroundStyle(.secondary)
        Spacer()
        Button("Restore Default Shortcuts") { controller.restoreDefaultShortcuts() }
      }
      .padding(16)
    }
    .onChange(of: group) { controller.record(nil) }
    .onDisappear { controller.record(nil) }
  }
}

/// One action and its key. Clicking the key records a new one; the clear button unbinds it.
/// The action stays in the menu bar menu either way.
private struct ShortcutRow: View {
  let controller: Controller
  let action: ShortcutAction
  let keys: KeyCombo?

  var body: some View {
    let recording = controller.recording == action.name
    HStack {
      Text(action.title)
      Spacer()
      Button {
        controller.record(recording ? nil : action.name)
      } label: {
        Text(recording ? "Press Keys…" : keys?.symbols ?? "Record Shortcut")
          .frame(minWidth: 120)
          .foregroundStyle(recording ? Color.accentColor : .primary)
      }
      .accessibilityLabel(
        recording
          ? "Recording shortcut for \(action.title)"
          : "Shortcut for \(action.title): \(keys?.symbols ?? "none")")
      Button("Clear", systemImage: "xmark.circle") { controller.bind(action.name, to: nil) }
        .labelStyle(.iconOnly)
        .disabled(keys == nil)
        .accessibilityLabel("Clear shortcut for \(action.title)")
        .help("Clear shortcut")
    }
  }
}
