import BallastCore
import CoreGraphics
import Foundation

struct AnchorChoice {
  let title: String
  let selected: Bool
  let action: WindowAction?

  static func choices(for window: WindowSummary) -> [Self] {
    let current = window.anchor?.axes ?? []
    return ShortcutAction.anchorChoices.compactMap { command in
      guard case .preserve(_, let axes) = command.action else { return nil }
      let selected = axes == current && !axes.isEmpty
      let enabled =
        axes != current && window.listed && (axes.isSubset(of: current) || window.canCaptureAnchor)
      return Self(
        title: command.title, selected: selected,
        action: enabled ? window.name.map { .preserve($0, axes) } : nil)
    }
  }
}

/// Plain-language result of a window's saved size anchor, from its committed outcome.
struct AnchorStatus: Equatable {
  /// One per selected axis, width then height.
  let lines: [String]
  /// True when a selected axis is constrained, not merely suspended.
  let warning: Bool
  let mark: String

  func detail(_ label: String) -> String {
    "\(label)\n\(lines.joined(separator: "\n"))"
  }

  init?(_ window: WindowSummary) {
    guard let anchor = window.anchor else { return nil }
    var lines: [String] = []
    var warning = false
    let axes: [(String, CGFloat?, LayoutGeometry.AnchorSpan?)] = [
      ("Width", anchor.width, window.anchorOutcome?.width),
      ("Height", anchor.height, window.anchorOutcome?.height),
    ]
    for (name, fraction, span) in axes {
      guard let fraction else { continue }
      let (line, constrained) = Self.line(name, fraction: fraction, span: span)
      lines.append(line)
      warning = warning || constrained
    }
    self.lines = lines
    self.warning = warning
    let axesLabel = lines.count == 2 ? "size" : anchor.width != nil ? "width" : "height"
    mark = "Anchored \(axesLabel)\(warning ? "!" : "") — "
  }

  private static func line(
    _ axis: String, fraction: CGFloat, span: LayoutGeometry.AnchorSpan?
  ) -> (String, Bool) {
    let percent = Double(fraction).formatted(.percent.precision(.fractionLength(0...1)))
    guard let span, let requested = span.requested else {
      return ("\(axis) anchor suspended. Saved \(percent).", false)
    }
    let asked = "Requested \(percent) (\(points(requested)))"
    let got = points(span.length)
    switch span.constraint {
    case nil:
      return ("\(axis) fits: \(percent) (\(got)).", false)
    case .minimum:
      return ("\(axis) raised to an app’s minimum. \(asked); actual \(got).", true)
    case .shortage:
      return ("\(axis) limited by other windows. \(asked); available \(got).", true)
    case .surplus:
      return ("\(axis) expanded to fill the layout. \(asked); actual \(got).", true)
    case .shared:
      return ("\(axis) set by a shared span or group. \(asked); actual \(got).", true)
    case .suspended:
      return ("\(axis) anchor suspended. Saved \(percent) (\(points(requested))).", false)
    }
  }

  private static func points(_ value: CGFloat) -> String {
    String(format: "%.0f pt", Double(value))
  }
}
