import BallastCore
import SwiftUI

struct LayoutSettings: View {
  let config: Configuration
  let edit: (@escaping (inout Configuration) throws -> Void) -> Void
  @State private var layout = LayoutName.stack
  /// A percentage held until it settles. Retile and write the file once, not on every tick.
  private struct Held: Equatable {
    var field: WritableKeyPath<LayoutPreferences, Int>
    var value: Int
  }
  @State private var held: Held?
  /// A mouse drag saves on release, not on the timer.
  @State private var dragging = false

  private var preferences: LayoutPreferences {
    var result = config.layouts
    if let held { result[keyPath: held.field] = held.value }
    return result
  }

  private var isDefault: Bool {
    var reset = preferences
    reset.reset(layout)
    return reset == preferences
  }

  var body: some View {
    VStack(spacing: 0) {
      Picker("Layout to customize", selection: $layout) {
        ForEach(LayoutName.all, id: \.self) { Text($0.title).tag($0) }
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .padding([.top, .horizontal], 20)

      Form {
        Section {
          HStack(spacing: 24) {
            LayoutPreview(
              layout: layout, preferences: preferences, innerGap: config.innerGap,
              outerGap: config.outerGap)
            VStack(alignment: .leading, spacing: 6) {
              Text(layout.title).font(.headline)
              Text(summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(.vertical, 8)
        }
        Section { controls }
        CycleLayoutsSection(config: config, edit: edit)
      }
      .toggleStyle(.switch)
      .id(layout)

      HStack {
        Text("Defaults apply across display setups. Assign layouts in Spaces.")
          .foregroundStyle(.secondary)
        Spacer()
        Button("Reset \(layout.title)") { [layout] in
          held = nil
          edit { $0.layouts.reset(layout) }
        }
        .disabled(isDefault)
      }
      .padding(16)
    }
    .saveWhenSettled(dragging ? nil : held, save: save)
  }

  private func hold(_ field: WritableKeyPath<LayoutPreferences, Int>, _ value: Int) {
    if held?.field != field { save() }
    held = Held(field: field, value: value)
  }

  private func save() {
    guard let held else { return }
    self.held = nil
    guard held.value != config.layouts[keyPath: held.field] else { return }
    edit { $0.layouts[keyPath: held.field] = held.value }
  }

  private var summary: String {
    switch layout {
    case .stack:
      "The first window takes one side. The others stack on the opposite side. A single window fills the screen."
    case .floating:
      "Windows stay where you put them. Ballast moves a window back if you can’t reach its title bar. These rules also apply to windows you float in other layouts."
    case .monocle:
      "Show one window at a time. Reduce its width or height to keep it centered on a large display."
    case .bsp:
      "Each split gives the first pane the share you choose. The rest splits in the other direction. Dividers you move keep their positions."
    case .grid:
      "Windows fill rows from left to right. Ballast adjusts the grid if a window needs more room."
    case .track:
      "Group consecutive windows into columns or rows. Tracks you group, split or resize by hand keep their arrangement."
    case .scrolling:
      "Focus moves along a strip of windows. Only whole columns appear. Columns you resize keep their widths."
    default: ""
    }
  }

  @ViewBuilder private var controls: some View {
    switch layout {
    case .stack:
      Picker("Primary window side", selection: binding(\.stackPrimaryRight)) {
        Text("Left").tag(false)
        Text("Right").tag(true)
      }
      percent("Primary window width", \.stackWidth, in: LayoutPreferences.stackWidthRange)
    case .floating:
      Toggle("Keep windows fully on screen", isOn: binding(\.floatingKeepInside))
      Picker("When bringing a window back", selection: binding(\.floatingCenterOnRecovery)) {
        Text("Move to Nearest Edge").tag(false)
        Text("Center on Screen").tag(true)
      }
    case .monocle:
      percent("Window width", \.monocleWidth, in: LayoutPreferences.monocleSizeRange)
      percent("Window height", \.monocleHeight, in: LayoutPreferences.monocleSizeRange)
      Toggle("Use the screen edge gap", isOn: binding(\.monocleUseGaps))
    case .bsp:
      Picker("First split", selection: binding(\.bspFirstSplit)) {
        Text("Automatic").tag(LayoutPreferences.Split.automatic)
        Text("Columns").tag(LayoutPreferences.Split.columns)
        Text("Rows").tag(LayoutPreferences.Split.rows)
      }
      percent("First pane’s share of each split", \.bspRatio, in: LayoutPreferences.bspRatioRange)
    case .grid:
      Picker("Preferred columns", selection: binding(\.gridColumns)) {
        Text("Automatic").tag(0)
        ForEach(LayoutPreferences.gridColumnsRange.dropFirst(), id: \.self) { count in
          Text(count, format: .number).tag(count)
        }
      }
      Toggle("Stretch the last row to fill the width", isOn: binding(\.gridStretchLastRow))
    case .track:
      Picker("Orientation", selection: binding(\.trackRows)) {
        Text("Columns").tag(false)
        Text("Rows").tag(true)
      }
      Picker("Windows per track", selection: binding(\.trackGroupSize)) {
        ForEach(LayoutPreferences.trackGroupSizeRange, id: \.self) { count in
          Text(count, format: .number).tag(count)
        }
      }
    case .scrolling:
      percent("Default column width", \.scrollingWidth, in: LayoutPreferences.scrollingWidthRange)
      Picker("When focus changes", selection: binding(\.scrollingFocusFirst)) {
        Text("Center Focused Column").tag(false)
        Text("Show Focused Column First").tag(true)
      }
      Toggle("Center columns in unused space", isOn: binding(\.scrollingCenter))
    default: EmptyView()
    }
  }

  private func percent(
    _ title: String, _ field: WritableKeyPath<LayoutPreferences, Int>, in range: ClosedRange<Int>
  ) -> some View {
    let value = Binding(get: { preferences[keyPath: field] }, set: { hold(field, $0) })
    let slider = Binding<Double>(
      get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0) })
    let display = "\(preferences[keyPath: field])%"
    return LabeledContent(title) {
      HStack(spacing: 8) {
        Slider(value: slider, in: Double(range.lowerBound)...Double(range.upperBound), step: 1) {
          Text(title)
        } onEditingChanged: { editing in
          dragging = editing
          if !editing { save() }
        }
        .labelsHidden()
        .accessibilityValue(display)
        .frame(width: 200)
        Text(display).monospacedDigit().frame(width: 44, alignment: .trailing)
        Stepper(title, value: value, in: range)
          .labelsHidden()
          .accessibilityValue(display)
      }
    }
  }

  private func binding<T>(_ field: WritableKeyPath<LayoutPreferences, T>) -> Binding<T> {
    Binding(
      get: { config.layouts[keyPath: field] },
      set: { value in edit { $0.layouts[keyPath: field] = value } })
  }
}

/// Chooses which layouts Cycle Layout visits and in what order. Included layouts come first,
/// in cycle order; the rest follow. Direct shortcuts and saved layouts are unaffected.
struct CycleLayoutsSection: View {
  let config: Configuration
  let edit: (@escaping (inout Configuration) throws -> Void) -> Void

  var body: some View {
    let included = config.cycleOrder
    let rows = included + LayoutName.all.filter { !included.contains($0) }
    Section {
      ForEach(rows, id: \.self) { layout in
        let index = included.firstIndex(of: layout)
        HStack {
          Toggle(
            layout.title,
            isOn: Binding(
              get: { index != nil },
              set: { on in edit { $0.setCycleFavorite(layout, on) } })
          )
          .disabled(included.count == 1 && index != nil)
          .accessibilityHint(
            included.count == 1 && index != nil
              ? "At least one layout must stay in Cycle Layout." : "Include in Cycle Layout")
          Button("Move \(layout.title) Up", systemImage: "chevron.up") {
            edit { $0.moveCycleFavorite(layout, by: -1) }
          }
          .disabled(index == nil || index == 0)
          Button("Move \(layout.title) Down", systemImage: "chevron.down") {
            edit { $0.moveCycleFavorite(layout, by: 1) }
          }
          .disabled(index == nil || index == included.count - 1)
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
      }
    } header: {
      Text("Cycle Layout")
    } footer: {
      Text("Choose which layouts to cycle through and in what order. Direct shortcuts still work.")
    }
  }
}

/// Use the placement engine so the example follows the same rules as a real Space.
private struct LayoutPreview: View {
  let layout: LayoutName
  let preferences: LayoutPreferences
  let innerGap: Int
  let outerGap: Int

  var body: some View {
    let count =
      switch layout {
      case .floating: 3
      case .grid: max(5, preferences.gridColumns + 1)
      case .track, .scrolling: 6
      default: 4
      }
    let windows = (1...count).map { WindowID(pid: 0, number: $0) }
    let focus = windows[layout == .scrolling ? 1 : 0]
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1200, height: 720), gap: CGFloat(innerGap),
      outerGap: CGFloat(outerGap), windows: windows, preferences: preferences)
    if layout == .floating {
      input.frames = [
        windows[0]: CGRect(x: 1400, y: 310, width: 540, height: 310),
        windows[1]: CGRect(x: 100, y: 110, width: 600, height: 340),
        windows[2]: CGRect(x: 900, y: 90, width: 440, height: 290),
      ]
    }
    var state = SpaceLayoutState(layout: layout)
    state.applyPreferences(preferences, replacing: LayoutPreferences())
    let arrangement = state.arrange(input, focus: focus)
    let frames = layout == .floating ? arrangement.floats : arrangement.tiles
    return ZStack(alignment: .topLeading) {
      Color.clear
      ForEach(frames, id: \.window) { tile in
        let selected = tile.window == focus
        let shape = RoundedRectangle(cornerRadius: 4)
        shape.fill(.background)
          .overlay { shape.fill(Color.accentColor.opacity(selected ? 0.2 : 0.04)) }
          .overlay {
            shape.strokeBorder(
              selected ? Color.accentColor : .secondary, lineWidth: selected ? 2 : 1)
          }
          .overlay {
            if tile.frame.width >= 100 && tile.frame.height >= 90 {
              Text(tile.window.number, format: .number).font(.caption.weight(.medium))
            }
          }
          .frame(width: tile.frame.width / 5, height: tile.frame.height / 5)
          .offset(x: tile.frame.minX / 5, y: tile.frame.minY / 5)
          .zIndex(selected ? 1 : 0)
      }
    }
    .frame(width: 240, height: 144)
    .background(.quaternary)
    .clipShape(.rect(cornerRadius: 8))
    .accessibilityHidden(true)
  }
}
