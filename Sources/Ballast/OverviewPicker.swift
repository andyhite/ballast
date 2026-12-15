import AppKit
import BallastCore
import Observation

/// Only a confirmed row leaves the picker. Browsing never sends window or Space actions.
@MainActor @Observable
final class OverviewPicker {
  struct Row: Identifiable {
    let item: BarWindow
    let context: String
    let startsSection: Bool
    var id: WindowID { item.id }
    var label: String { "\(item.label), \(context)" }
  }

  private var state: ObserverState
  private let excluding: WindowID?
  private(set) var rows: [Row] = []
  private(set) var index = 0
  var selection: Row? { rows.isEmpty ? nil : rows[index] }
  var query = "" { didSet { reload() } }

  init(state: ObserverState, excluding: WindowID? = nil) {
    self.state = state
    self.excluding = excluding
    let focused = state.spaces.first(where: \.focused)?.id
    reload(selecting: state.windows.first { $0.space == focused && $0.active }?.id)
  }

  func update(_ state: ObserverState) {
    self.state = state
    reload()
  }

  private func reload(selecting initial: WindowID? = nil) {
    let overview = Overview(
      placement: state.placement, spaces: state.spaces, windows: state.windows,
      query: query, excluding: excluding, selection: initial ?? selection?.id)
    var matches: [Row] = []
    for display in overview.displays {
      for section in display.sections {
        let context = "\(display.title) · \(section.space.name)"
        for (offset, item) in SpaceBar.labeled(section.windows).enumerated() {
          if item.id == overview.selection { index = matches.count }
          matches.append(
            Row(item: item, context: context, startsSection: offset == 0 && !matches.isEmpty))
        }
      }
    }
    rows = matches
  }

  func move(by step: Int) {
    guard !rows.isEmpty else { return }
    index = min(max(index + step, 0), rows.count - 1)
  }

  /// A click can arrive from a row that disappeared during a refresh.
  func contains(_ row: Row) -> Bool {
    rows.contains { $0.id == row.id && $0.item.window.name == row.item.window.name }
  }
}
