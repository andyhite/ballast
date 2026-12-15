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

  var body: some View {
    Form {
      Section {
        ApplicationPicker(apps: apps, selection: draft.bundleID) { id in
          draft = Rule(bundleID: id, policy: .tile)
          refresh += 1
          windows = []
          example = nil
        }
        if !draft.bundleID.isEmpty {
          windowMenu
          if let match = Binding($draft.match) {
            matchFields(match)
          }
          HStack {
            actions($draft)
            Spacer()
            let duplicate = config.appRules.contains { $0.id == draft.id }
            Button(duplicate ? "Rule Already Exists" : "Add Rule", systemImage: "plus") {
              let rule = draft
              edit { $0.setRule(rule) }
            }
            .disabled(
              duplicate || draft.match?.value.trimmingCharacters(in: .whitespacesAndNewlines) == "")
          }
        }
      } header: {
        Text("New Rule")
      } footer: {
        Text(
          "The first matching rule wins when a window opens. All Windows is the fallback.")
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
    .task { apps = await RuleApplication.load() }
    .task(id: refresh) {
      guard refresh != 0 else { return }
      await refreshWindows()
    }
  }

  private func refreshWindows() async {
    guard !draft.bundleID.isEmpty else { return }
    let result = await loadWindows(draft.bundleID)
    if !Task.isCancelled { windows = result }
  }

  private var windowMenu: some View {
    LabeledContent("Window") {
      Menu {
        Button("All Windows") {
          example = nil
          draft.match = nil
        }
        Button("Custom Match…") {
          example = nil
          draft.match = .init(field: .title, comparison: .contains, value: "")
        }
        Section("Known Windows") {
          if windows.isEmpty { Text("No known windows") }
          ForEach(windows) { window in
            Button(window.label) {
              example = window
              draft.match = .init(
                field: window.title.isEmpty ? .identifier : .title, comparison: .equals,
                value: window.title.isEmpty ? window.identifier ?? "" : window.title)
            }
            .disabled(window.title.isEmpty && (window.identifier ?? "").isEmpty)
          }
        }
      } label: {
        Text(example?.label ?? (draft.match == nil ? "All Windows" : "Custom Match"))
          .lineLimit(1).truncationMode(.middle)
      }
      .frame(width: 320)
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
      .frame(width: 142)
      .onChange(of: match.wrappedValue.field) {
        guard let example else { return }
        match.wrappedValue.value =
          match.wrappedValue.field == .title ? example.title : example.identifier ?? ""
      }
      Picker("Comparison", selection: match.comparison) {
        ForEach(Rule.Match.Comparison.allCases, id: \.self) { Text($0.label).tag($0) }
      }
      .labelsHidden()
      .frame(width: 118)
      TextField("Match text", text: match.value, prompt: Text("Text to match (ignores case)"))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
    }
  }

  private func ruleRow(_ rule: Rule) -> some View {
    let app = apps.first { $0.id == rule.bundleID }
    let name = app?.name ?? rule.bundleID
    let condition =
      rule.match.map { "\($0.field.label) \($0.comparison.label) “\($0.value)”" } ?? "All Windows"
    return HStack {
      RuleAppIcon(path: app?.path)
      VStack(alignment: .leading) {
        Text(name).lineLimit(1).help(rule.bundleID)
        Text(condition).foregroundStyle(.secondary).lineLimit(2).help(condition)
      }
      Spacer()
      actions(Binding(get: { rule }, set: { next in edit { $0.setRule(next) } }))
      Button("Remove", systemImage: "minus.circle") {
        edit { $0.removeRule(bundleID: rule.bundleID, match: rule.match) }
      }
      .labelStyle(.iconOnly)
      .accessibilityLabel("Remove rule for \(name), \(condition)")
      .help("Remove rule")
    }
  }

  @ViewBuilder private func actions(_ rule: Binding<Rule>) -> some View {
    Picker("Space", selection: rule.space) {
      Text("Focused Space").tag(UInt64?.none)
      ForEach(config.spaces, id: \.id) { Text($0.name).tag(UInt64?.some($0.id)) }
    }
    .labelsHidden()
    .frame(width: 180)
    .disabled(rule.wrappedValue.policy == .ignore)
    Picker("Policy", selection: rule.policy) {
      Text("Tile").tag(Rule.Policy.tile)
      Text("Float").tag(Rule.Policy.float)
      Text("Ignore").tag(Rule.Policy.ignore)
    }
    .labelsHidden()
    .frame(width: 100)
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

private struct ApplicationPicker: View {
  let apps: [RuleApplication]
  let selection: String
  let choose: (String) -> Void
  @State private var showing = false
  @State private var search = ""
  @State private var hoveredID: String?

  var body: some View {
    LabeledContent("Application") {
      Button {
        search = ""
        hoveredID = nil
        showing = true
      } label: {
        HStack {
          if let app = apps.first(where: { $0.id == selection }) {
            RuleAppIcon(path: app.path)
            Text(app.name).lineLimit(1)
          } else {
            Text("Choose Application…")
          }
          Spacer()
          Image(systemName: "chevron.up.chevron.down")
        }
        .frame(width: 300)
      }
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
                    Button {
                      choose(app.id)
                      showing = false
                    } label: {
                      HStack {
                        RuleAppIcon(path: app.path)
                        Text(app.name).lineLimit(1)
                      }
                      .frame(maxWidth: .infinity, alignment: .leading)
                      .padding(.horizontal, 6)
                      .padding(.vertical, 5)
                      .background(
                        .primary.opacity(hoveredID == app.id ? 0.1 : 0),
                        in: .rect(cornerRadius: 7)
                      )
                      .contentShape(.rect(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                      if inside {
                        hoveredID = app.id
                      } else if hoveredID == app.id {
                        hoveredID = nil
                      }
                    }
                    .help(app.id)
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
}

extension RuleWindow {
  fileprivate var label: String {
    title.isEmpty ? identifier ?? "Untitled Window \(id.number)" : title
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
