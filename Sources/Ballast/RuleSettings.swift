import BallastCore
import SwiftUI

private typealias Rule = Configuration.AppRule

struct RuleSettings: View {
  let config: Configuration
  let edit: (@escaping (inout Configuration) throws -> Void) -> Void
  let loadWindows: (String) async -> [RuleWindow]
  @State private var apps: [RuleApplication] = []
  @State private var draft = Rule(bundleID: "", policy: .tile)
  @State private var windows: [RuleWindow] = []
  @State private var example: RuleWindow?
  @State private var refresh = 0
  @State private var loaded = false

  private var defaults: Set<String> {
    Set(config.appRules.compactMap { $0.match == nil ? $0.bundleID : nil })
  }

  var body: some View {
    ScrollViewReader { proxy in
      ruleForm
        .onChange(of: draft.bundleID) {
          if !draft.bundleID.isEmpty { proxy.scrollTo("newRule", anchor: .top) }
        }
    }
    .task { await RuleApplication.load { apps = $0 } }
    .task(id: refresh) { await refreshWindows() }
  }

  private var ruleForm: some View {
    Form {
      Section("New Rule") {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
          GridRow {
            Text("Application")
            ApplicationPicker(apps: apps, selection: draft.bundleID, defaults: defaults) { id in
              select(id)
            }
          }
          if !draft.bundleID.isEmpty {
            GridRow {
              Text("Windows")
              windowMenu
            }
            if let match = Binding($draft.match) {
              GridRow {
                Text("Match")
                matchFields(match)
              }
            }
            GridRow {
              Text("Preview")
              RuleMatchPreview(config: config, draft: draft, windows: windows, loaded: loaded)
            }
            GridRow {
              Text("Behavior")
              policyPicker($draft.policy, windowRule: draft.match != nil)
                .pickerStyle(.segmented)
            }
            if draft.policy != .ignore && draft.policy != .immersive {
              GridRow {
                Text("Open in")
                spacePicker($draft.space).pickerStyle(.menu)
              }
            }
          }
        }
        .padding(.vertical, 6)
        .id("newRule")
        if !draft.bundleID.isEmpty {
          saveRow
        }
      }
      if config.appRules.isEmpty {
        ContentUnavailableView(
          "No App Rules", systemImage: "app.badge",
          description: Text("Choose where new windows open and whether they tile or float.")
        )
        .frame(maxWidth: .infinity)
      } else {
        Section("App Rules") {
          ForEach(config.appRules) { rule in
            ruleRow(rule)
          }
        }
      }
    }
  }

  private func select(_ id: String) {
    draft = Rule(bundleID: id, policy: .tile)
    example = nil
    windows = []
    loaded = false
    refresh += 1
  }

  private var saveRow: some View {
    let duplicate = config.appRules.contains { $0.id == draft.id }
    let empty = draft.match?.value.trimmingCharacters(in: .whitespacesAndNewlines) == ""
    let invalid = draft.policy == .immersive && draft.match != nil
    return HStack {
      Text(
        duplicate
          ? "This rule already exists."
          : invalid
            ? "Immersive applies to the whole app. Choose All Windows."
            : "Applies to new windows only."
      )
        .font(.callout)
        .foregroundStyle(.secondary)
      Spacer()
      Button("Add Rule", systemImage: "plus") {
        var rule = draft
        if rule.policy == .immersive { rule.space = nil }
        edit { $0.setRule(rule) }
      }
      .buttonStyle(.borderedProminent)
      .disabled(duplicate || empty || invalid)
    }
    .onChange(of: config.appRules) { previous, _ in
      if duplicate && !previous.contains(where: { $0.id == draft.id }) { select("") }
    }
  }

  private func refreshWindows() async {
    guard !draft.bundleID.isEmpty else { return }
    let result = await loadWindows(draft.bundleID)
    if !Task.isCancelled {
      windows = result
      loaded = true
    }
  }

  private var windowMenu: some View {
    let windowValue = RuleLabels.window(example: example?.label, hasMatch: draft.match != nil)
    return HStack {
      Menu {
        Button("All Windows") {
          example = nil
          draft.match = nil
        }
        .disabled(defaults.contains(draft.bundleID))
        Button("Custom Match…") {
          example = nil
          draft.match = .init(field: .title, comparison: .contains, value: "")
        }
        Section("Known Windows") {
          if windows.isEmpty { Text("No known windows") }
          ForEach(windows) { window in
            Button(WindowSummary.menuText(window.label)) {
              example = window
              draft.match = .init(
                field: window.title.isEmpty ? .identifier : .title, comparison: .equals,
                value: window.title.isEmpty ? window.identifier ?? "" : window.title)
            }
            .help(window.label)
            .accessibilityLabel(window.label)
            .disabled(window.title.isEmpty && (window.identifier ?? "").isEmpty)
          }
        }
      } label: {
        Text(windowValue)
          .lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .menuStyle(.button)
      .menuIndicator(.visible)
      .accessibilityLabel("Windows")
      .accessibilityValue(windowValue)
      Button("Refresh Windows", systemImage: "arrow.clockwise") { refresh += 1 }
        .labelStyle(.iconOnly)
        .help("Refresh known windows")
    }
  }

  private func matchFields(_ match: Binding<Rule.Match>) -> some View {
    HStack {
      Picker("Window attribute", selection: match.field) {
        ForEach(Rule.Match.Field.allCases, id: \.self) { Text($0.label).tag($0) }
      }
      .labelsHidden()
      .fixedSize()
      .onChange(of: match.wrappedValue.field) {
        guard let example else { return }
        match.wrappedValue.value =
          match.wrappedValue.field == .title ? example.title : example.identifier ?? ""
      }
      Picker("Comparison", selection: match.comparison) {
        ForEach(Rule.Match.Comparison.allCases, id: \.self) { Text($0.label).tag($0) }
      }
      .labelsHidden()
      .fixedSize()
      TextField("Match text", text: match.value, prompt: Text("Text to match (ignores case)"))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
    }
  }

  private func ruleRow(_ rule: Rule) -> some View {
    let app = apps.first { $0.id == rule.bundleID }
    let name = app?.name ?? rule.bundleID
    let condition = RuleLabels.condition(rule)
    let id = rule.id
    func change(_ field: Configuration.RuleEdit) { edit { try $0.editRule(id, field) } }
    return HStack {
      RuleAppIcon(path: app?.path)
      VStack(alignment: .leading) {
        Text(name).lineLimit(1).help(rule.bundleID)
        Text(condition).foregroundStyle(.secondary).lineLimit(2).help(condition)
      }
      Spacer()
      spacePicker(Binding(get: { rule.space }, set: { change(.space($0)) }))
        .disabled(rule.policy == .ignore || rule.policy == .immersive)
        .frame(width: 180)
      policyPicker(
        Binding(get: { rule.policy }, set: { change(.policy($0)) }), windowRule: rule.match != nil
      )
      .frame(width: 100)
      Button("Add Window Rule", systemImage: "plus.circle") {
        select(rule.bundleID)
        draft.match = .init(field: .title, comparison: .contains, value: "")
      }
      .labelStyle(.iconOnly)
      .accessibilityLabel("Add window rule for \(name)")
      .help("Add window rule for \(name)")
      Button("Remove", systemImage: "minus.circle") {
        change(.remove)
      }
      .labelStyle(.iconOnly)
      .accessibilityLabel("Remove rule for \(name), \(condition)")
      .help("Remove rule")
    }
  }

  private func spacePicker(_ space: Binding<UInt64?>) -> some View {
    Picker("Space", selection: space) {
      Text("Focused Space").tag(UInt64?.none)
      ForEach(config.spaces, id: \.id) { Text($0.name).tag(UInt64?.some($0.id)) }
    }
    .labelsHidden()
  }

  private func policyPicker(_ policy: Binding<Rule.Policy>, windowRule: Bool) -> some View {
    Picker("Policy", selection: policy) {
      Text("Tile").tag(Rule.Policy.tile)
      Text("Float").tag(Rule.Policy.float)
      Text("Ignore").tag(Rule.Policy.ignore)
      if !windowRule { Text("Immersive").tag(Rule.Policy.immersive) }
    }
    .labelsHidden()
  }
}

private struct RuleAppIcon: View {
  let path: String?

  var body: some View {
    Group {
      if let path {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
          .renderingMode(.original)
          .resizable()
      } else {
        Image(systemName: "app.dashed")
      }
    }
    .frame(width: 20, height: 20)
    .accessibilityHidden(true)
  }
}

/// Rule labels shared by Settings, VoiceOver and the menu.
enum RuleLabels {
  static func application(_ app: RuleApplication?, selection: String) -> String {
    app?.name ?? (selection.isEmpty ? "None" : selection)
  }

  static func window(example: String?, hasMatch: Bool) -> String {
    example ?? (hasMatch ? "Custom Match" : "All Windows")
  }

  static func condition(_ rule: Configuration.AppRule) -> String {
    rule.match.map { "\($0.field.label) \($0.comparison.label) “\($0.value)”" } ?? "All Windows"
  }

  static func summary(_ rule: Configuration.AppRule, in config: Configuration) -> String {
    let label = "\(rule.bundleID) — \(condition(rule)): \(rule.policy.rawValue.capitalized)"
    guard rule.policy != .ignore, rule.policy != .immersive else { return label }
    let target = config.spaces.first { $0.id == rule.space }?.name ?? "Focused Space"
    return "\(label) in \(target)"
  }
}

private struct ApplicationPicker: View {
  let apps: [RuleApplication]
  let selection: String
  let defaults: Set<String>
  let choose: (String) -> Void
  @State private var showing = false
  @State private var search = ""
  @State private var hoveredID: String?

  var body: some View {
    let app = apps.first { $0.id == selection }
    let value = RuleLabels.application(app, selection: selection)
    Button {
      search = ""
      hoveredID = nil
      showing = true
    } label: {
      HStack {
        if !selection.isEmpty {
          if let app { RuleAppIcon(path: app.path) }
          Text(value).lineLimit(1)
        } else {
          Text("Choose Application…")
        }
        Spacer()
        Image(systemName: "chevron.up.chevron.down")
      }
    }
    .accessibilityLabel("Application")
    .accessibilityValue(value)
    .popover(isPresented: $showing) {
      VStack {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Search applications", text: $search).textFieldStyle(.plain)
        }
        .padding(.horizontal, 6)
        let results = apps.filter {
          search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
            || $0.id.localizedCaseInsensitiveContains(search)
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach([true, false], id: \.self) { running in
              let group = results.filter { $0.running == running }
              if !group.isEmpty {
                Text(running ? "Running" : "Installed")
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(.secondary)
                  .accessibilityAddTraits(.isHeader)
                  .padding(.top, 10)
                  .padding(.leading, 6)
                  .padding(.bottom, 4)
                ForEach(group) { app in
                  let covered = defaults.contains(app.id)
                  Button {
                    choose(app.id)
                    showing = false
                  } label: {
                    HStack {
                      RuleAppIcon(path: app.path)
                      Text(app.name).lineLimit(1)
                      if covered {
                        Spacer()
                        Text("All Windows").font(.callout).foregroundStyle(.secondary)
                      }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background(
                      .primary.opacity(!covered && hoveredID == app.id ? 0.1 : 0),
                      in: .rect(cornerRadius: 7)
                    )
                    .contentShape(.rect(cornerRadius: 7))
                  }
                  .buttonStyle(.plain)
                  .disabled(covered)
                  .onHover { inside in
                    if inside {
                      hoveredID = app.id
                    } else if hoveredID == app.id {
                      hoveredID = nil
                    }
                  }
                  .help(covered ? "An All Windows rule already exists for \(app.name)" : app.id)
                }
              }
            }
          }
        }
        .overlay {
          if apps.isEmpty {
            ProgressView()
          } else if results.isEmpty {
            ContentUnavailableView.search(text: search)
          }
        }
      }
      .padding(12)
      .frame(width: 350, height: 350)
    }
  }
}

private struct RuleMatchPreview: View {
  let config: Configuration
  let draft: Rule
  let windows: [RuleWindow]
  let loaded: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      if !loaded {
        Text("Loading windows…")
      } else if windows.isEmpty {
        Text("No known windows to preview.")
      } else if draft.match?.value.trimmingCharacters(in: .whitespacesAndNewlines) == "" {
        Text("Enter text to preview matches.")
      } else {
        let matches = windows.filter {
          config.wouldApply(draft, title: $0.title, identifier: $0.identifier)
        }
        if matches.isEmpty {
          Text("No known windows match.")
        } else {
          Text("Matches \(matches.count) of \(windows.count) known windows")
          ForEach(matches.prefix(5)) { row($0) }
          if matches.count > 5 {
            DisclosureGroup("Show \(matches.count - 5) more") {
              ForEach(matches.dropFirst(5)) { row($0) }
            }
          }
        }
      }
    }
    .font(.callout)
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func row(_ window: RuleWindow) -> some View {
    HStack {
      Text(window.label).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
      if draft.match?.field == .identifier, let id = window.identifier, id != window.label {
        Text(id).lineLimit(1).truncationMode(.middle)
      }
      Text("#\(window.id.number)").fixedSize()
    }
    .accessibilityElement(children: .combine)
  }
}

extension RuleWindow {
  fileprivate var label: String {
    let original = title.isEmpty ? identifier ?? "Untitled Window \(id.number)" : title
    return nickname.map { "\($0) — \(original)" } ?? original
  }
}

extension Rule.Match.Field {
  fileprivate var label: String { self == .title ? "Title" : "Identifier" }
}

extension Rule.Match.Comparison {
  fileprivate var label: String {
    switch self {
    case .equals: "equals"
    case .contains: "contains"
    case .startsWith: "starts with"
    case .endsWith: "ends with"
    }
  }
}
