import BallastCore
import SwiftUI

struct LayoutSettings: View {
  let controller: Controller

  var body: some View {
    Form {
      Section {
        width(
          "Stack", "Primary window width", "rectangle.split.2x1", \.stackWidth,
          in: LayoutPreferences.stackWidthRange)
        Toggle(isOn: binding(\.floatingKeepInside)) {
          label("Floating", "Keep windows fully on screen", "macwindow.on.rectangle")
        }
        Toggle(isOn: binding(\.monocleUseGaps)) {
          label("Monocle", "Use the screen edge gap", "rectangle.inset.filled")
        }
        Picker(selection: binding(\.bspFirstSplit)) {
          Text("Automatic").tag(LayoutPreferences.Split.automatic)
          Text("Columns").tag(LayoutPreferences.Split.columns)
          Text("Rows").tag(LayoutPreferences.Split.rows)
        } label: {
          label("BSP", "First split", "rectangle.split.2x2")
        }
        Picker(selection: binding(\.gridColumns)) {
          Text("Automatic").tag(0)
          ForEach(LayoutPreferences.gridColumnsRange.dropFirst(), id: \.self) { count in
            Text(count, format: .number).tag(count)
          }
        } label: {
          label("Grid", "Preferred number of columns", "square.grid.3x3")
        }
        Picker(selection: binding(\.trackRows)) {
          Text("Columns").tag(false)
          Text("Rows").tag(true)
        } label: {
          label("Track", "Default orientation", "rectangle.split.3x1")
        }
        width(
          "Scrolling", "Default column width", "rectangle.3.group", \.scrollingWidth,
          in: LayoutPreferences.scrollingWidthRange)
      } header: {
        Text("Layout Defaults")
      } footer: {
        Text(
          "These settings apply across display setups. Choose a layout for each Space in Spaces.")
      }
    }
    .toggleStyle(.switch)
  }

  private func label(_ name: String, _ detail: String, _ symbol: String) -> some View {
    Label {
      VStack(alignment: .leading, spacing: 2) {
        Text(name).fontWeight(.medium)
        Text(detail).font(.subheadline).foregroundStyle(.secondary)
      }
    } icon: {
      Image(systemName: symbol).foregroundStyle(.tint).frame(width: 24)
    }
  }

  private func width(
    _ name: String, _ detail: String, _ symbol: String,
    _ field: WritableKeyPath<LayoutPreferences, Int>, in range: ClosedRange<Int>
  ) -> some View {
    let value = binding(field)
    return Stepper(value: value, in: range) {
      HStack {
        label(name, detail, symbol)
        Spacer()
        Text("\(value.wrappedValue)%").monospacedDigit().foregroundStyle(.secondary)
      }
    }
    .accessibilityLabel("\(name): \(detail)")
    .accessibilityValue("\(value.wrappedValue) percent")
  }

  private func binding<T>(_ field: WritableKeyPath<LayoutPreferences, T>) -> Binding<T> {
    Binding(
      get: { controller.config.layouts[keyPath: field] },
      set: { value in controller.edit { $0.layouts[keyPath: field] = value } })
  }
}
