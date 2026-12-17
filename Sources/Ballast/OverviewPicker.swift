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
    /// Set only while choosing a Compare partner; the window cannot be chosen.
    var refusal: CompareRefusal?
    var id: WindowID { item.id }
    var reason: String? { refusal?.explanation }
    var label: String {
      var base = "\(item.label), \(context)"
      if let stack = item.window.stackDescription { base += ", \(stack)" }
      return reason.map { "\(base), unavailable: \($0)" } ?? base
    }
  }

  private var state: ObserverState
  private let excluding: WindowID?
  private(set) var rows: [Row] = []
  private(set) var index = 0
  var selection: Row? { rows.isEmpty ? nil : rows[index] }
  /// A Compare partner is being chosen; infeasible rows stay visible but cannot be chosen.
  var comparing: Bool {
    if case .picking = state.comparison?.phase { return true }
    return false
  }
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
    let refusals = comparing ? state.comparisonRefusals : [:]
    for display in overview.displays {
      for section in display.sections {
        let context = "\(display.title) · \(section.space.name)"
        for (offset, item) in SpaceBar.labeled(section.windows).enumerated() {
          if item.id == overview.selection { index = matches.count }
          matches.append(
            Row(
              item: item, context: context, startsSection: offset == 0 && !matches.isEmpty,
              refusal: refusals[item.id]))
        }
      }
    }
    rows = matches
  }

  func move(by step: Int) {
    guard !rows.isEmpty else { return }
    index = min(max(index + step, 0), rows.count - 1)
  }

  /// A click can arrive from a row that disappeared or became infeasible during a refresh.
  /// Returns the current row only when it can still be chosen.
  func choosable(_ row: Row) -> Row? {
    rows.first {
      $0.id == row.id && $0.item.window.name == row.item.window.name && $0.refusal == nil
    }
  }
}

extension CompareRefusal {
  var explanation: String {
    switch self {
    case .wrongPhase: "Compare is not ready"
    case .returning: "A window is still being returned"
    case .unavailable: "Window is no longer available"
    case .notOnDesktop: "Window is minimized, hidden or in full screen"
    case .duplicate: "Already one of the windows"
    case .invalidSize: "Window size cannot be compared"
    case .tooNarrow: "Too narrow to fit side by side"
    case .tooShort: "Too short to fit side by side"
    }
  }

  func message(label: (WindowID) -> String) -> String {
    guard case .returning(let window) = self else { return explanation }
    return "\(explanation): \(label(window))"
  }
}
