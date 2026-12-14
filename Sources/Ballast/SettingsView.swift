import BallastCore
import SwiftUI

/// The one Settings pane: the global Space list, shown once, with the selected setup's display
/// and layout per Space. Editing a setup that is not connected only writes the file; the live
/// arrangement reads the live setup's mapping alone, so the desktop never moves.
struct SettingsView: View {
  let controller: Controller
  @State private var picked: DisplaySetup?
  @State private var removing: SpaceID?
  @State private var newRule = ""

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
        Picker("Display setup", selection: Binding(get: { setup }, set: { picked = $0 })) {
          ForEach(setups, id: \.self) { s in
            Text(s == controller.liveSetup ? "\(s.title) (Live)" : s.title).tag(s)
          }
        }
        Text(
          isLive
            ? "Connected now. Changes apply to the desktop."
            : "Not connected. Changes are saved for this setup; the desktop does not change."
        )
        .foregroundStyle(.secondary)
      }
      Section("Spaces") {
        ForEach(Array(zip(config.spaceOrder, config.spaces).enumerated()), id: \.element.0) {
          index, pair in
          SpaceRow(
            controller: controller, id: pair.0, name: pair.1.name, setup: setup,
            resolved: resolution.spaces[pair.0],
            unsaved: isLive ? controller.unsavedLayout(of: pair.0) : nil,
            isFirst: index == 0, isLast: index == config.spaces.count - 1,
            canRemove: config.spaces.count > 1,
            remove: { removing = pair.0 })
        }
        Button("Add Space") {
          controller.edit { $0.addSpace() }
        }
      }
      Section("App Rules") {
        Text(
          "Apply when an app opens a window Ballast has not seen. Moving a window yourself always wins."
        )
        .foregroundStyle(.secondary)
        ForEach(config.appRules, id: \.bundleID) { rule in
          RuleRow(controller: controller, rule: rule)
        }
        HStack {
          TextField("Bundle identifier, e.g. com.apple.mail", text: $newRule)
            .onSubmit(addRule)
          Button("Add Rule", action: addRule)
            .disabled(newRule.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
      Section("Shortcuts") {
        Text(
          "Work from any app. Click a shortcut, then press the new keys; Escape cancels. "
            + "Every action is also in the menu bar menu."
        )
        .foregroundStyle(.secondary)
        let bound = Dictionary(
          config.shortcuts.compactMap { s in KeyCombo(s.keys).map { (s.action, $0) } }
        ) { first, _ in first }
        ForEach(ShortcutAction.all(spaces: config.spaces), id: \.name) { action in
          ShortcutRow(controller: controller, action: action, keys: bound[action.name])
        }
        if let error = controller.recordingError ?? controller.shortcutError {
          Text(error).foregroundStyle(.red)
        }
        Button("Restore Default Shortcuts") { controller.restoreDefaultShortcuts() }
      }
      if let error = controller.configError {
        Section { Text(error).foregroundStyle(.red) }
      }
    }
    .formStyle(.grouped)
    .frame(minWidth: 680, minHeight: 420)
    // Closing Settings mid-recording turns Ballast's keys back on.
    .onDisappear { controller.record(nil) }
    .sheet(item: $removing) { id in RemoveSpaceSheet(controller: controller, space: id) }
    .alert(
      "The configuration file changed",
      isPresented: Binding(get: { controller.heldEdit != nil }, set: { _ in })
    ) {
      Button("Reload File", role: .cancel) { controller.resolveHeldEdit(keep: false) }
      Button("Keep My Change") { controller.resolveHeldEdit(keep: true) }
    } message: {
      Text(
        "config.json was edited outside Settings since Ballast read it, so this change was not "
          + "saved. Reload File shows the file and drops the change. Keep My Change applies it "
          + "on top of the file as it is now.")
    }
  }

  private func addRule() {
    let bundleID = newRule.trimmingCharacters(in: .whitespaces)
    guard !bundleID.isEmpty else { return }
    controller.edit { $0.setRule(.init(bundleID: bundleID, policy: .tile)) }
    newRule = ""
  }
}

private struct SpaceRow: View {
  let controller: Controller
  let id: SpaceID
  let name: String
  let setup: DisplaySetup
  let resolved: ResolvedSpace?
  let unsaved: LayoutName?
  let isFirst: Bool
  let isLast: Bool
  let canRemove: Bool
  let remove: () -> Void
  @State private var draft = ""
  @FocusState private var editing: Bool

  var body: some View {
    HStack {
      TextField("Name of \(name)", text: $draft)
        .labelsHidden()
        .focused($editing)
        .onSubmit(commit)
        .onChange(of: editing) { if !editing { commit() } }
        .onAppear { draft = name }
        .onChange(of: name) { draft = name }
        .frame(minWidth: 120)
      if let resolved {
        Picker("Display for \(name)", selection: binding(\.role, resolved)) {
          ForEach(setup.roles, id: \.self) { Text(setup.title(of: $0)).tag($0) }
        }
        .labelsHidden()
        Picker("Saved layout for \(name)", selection: binding(\.layout, resolved)) {
          ForEach(LayoutName.all, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
      }
      if let unsaved {
        Text("Unsaved: \(unsaved.title)")
          .foregroundStyle(.orange)
          .accessibilityLabel("\(name) has an unsaved temporary layout, \(unsaved.title)")
        Button("Save to This Setup") { controller.perform(.saveLayout(id)) }
          .accessibilityLabel("Save \(unsaved.title) layout of \(name) to this setup")
      }
      Spacer()
      Button("Move Up", systemImage: "chevron.up") { move(-1) }
        .labelStyle(.iconOnly)
        .disabled(isFirst)
        .accessibilityLabel("Move \(name) up")
      Button("Move Down", systemImage: "chevron.down") { move(1) }
        .labelStyle(.iconOnly)
        .disabled(isLast)
        .accessibilityLabel("Move \(name) down")
      Button("Remove", systemImage: "minus.circle", action: remove)
        .labelStyle(.iconOnly)
        .disabled(!canRemove)
        .accessibilityLabel("Remove \(name)…")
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
    guard let index = controller.config.spaceOrder.firstIndex(of: id) else { return }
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
      Spacer()
      Picker("Space for \(rule.bundleID)", selection: field(\.space)) {
        Text("Focused Space").tag(UInt64?.none)
        ForEach(config.spaces, id: \.id) { Text($0.name).tag(UInt64?.some($0.id)) }
      }
      .labelsHidden()
      .disabled(rule.policy == .ignore)
      Picker("Policy for \(rule.bundleID)", selection: field(\.policy)) {
        Text("Tile").tag(Configuration.AppRule.Policy.tile)
        Text("Float").tag(Configuration.AppRule.Policy.float)
        Text("Ignore").tag(Configuration.AppRule.Policy.ignore)
      }
      .labelsHidden()
      Button("Remove", systemImage: "minus.circle") {
        controller.edit { $0.removeRule(bundleID: rule.bundleID) }
      }
      .labelStyle(.iconOnly)
      .accessibilityLabel("Remove rule for \(rule.bundleID)")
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
      Button(recording ? "Press Keys…" : keys?.symbols ?? "Record Shortcut") {
        controller.record(recording ? nil : action.name)
      }
      .accessibilityLabel(
        recording
          ? "Recording shortcut for \(action.title)"
          : "Shortcut for \(action.title): \(keys?.symbols ?? "none")")
      Button("Clear", systemImage: "xmark.circle") { controller.bind(action.name, to: nil) }
        .labelStyle(.iconOnly)
        .disabled(keys == nil)
        .accessibilityLabel("Clear shortcut for \(action.title)")
    }
  }
}
