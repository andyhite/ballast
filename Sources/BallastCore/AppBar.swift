import CoreGraphics
import Foundation

/// What the App Bar shows and where a drag lands. Order is always the Space's.
public enum AppBar {
  /// What releasing a dragged App Bar item does.
  public enum Drop: Equatable, Sendable {
    /// Send the window to this other Space without following.
    case send(SpaceID)
    /// Move the window to this Space-order position.
    case reorder(Int)
    /// Nothing: released over the window's own Space, or its position is unknown.
    case none
  }

  /// The Space a drag over `over` would send to: never the window's own Space, so the bar
  /// neither highlights nor dims for a send that cannot happen.
  public static func sendTarget(over: SpaceID?, from source: SpaceID) -> SpaceID? {
    over == source ? nil : over
  }

  /// The drop of the item at `index`, from Space `source`, released over Space Bar item
  /// `over` (if any) with its centre at `x` (nil when its position is unknown). Over a Space
  /// Bar item no reorder happens, even over the window's own Space.
  public static func drop(
    of index: Int, from source: SpaceID, over: SpaceID?, at x: CGFloat?, centers: [CGFloat]
  ) -> Drop {
    if over != nil { return sendTarget(over: over, from: source).map(Drop.send) ?? Drop.none }
    guard let x else { return .none }
    return .reorder(dropPosition(of: index, at: x, centers: centers))
  }

  /// Nickname, then title, then app name. Repeats are numbered as in the Space menus.
  public static func labels(_ windows: [WindowSummary]) -> [String] {
    WindowLabels.numbered(windows) { _, labels, suffix in labels.bar + suffix }
  }

  fileprivate static func base(_ window: WindowSummary) -> String {
    let title =
      window.name?.nickname ?? window.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return title.isEmpty ? window.app : title
  }

  /// Full text for help, VoiceOver and the compact Windows menu.
  public static func detail(_ window: WindowSummary, label: String) -> String {
    let base = Self.base(window)
    // Keep the number after status notes so middle truncation can't hide it.
    return detailBase(window, base: base) + label.dropFirst(base.count)
  }

  fileprivate static func detailBase(_ window: WindowSummary, base: String) -> String {
    let note =
      (overflowNote(window).map { " — \($0)" } ?? "")
      + (window.stackDescription.map { " — \($0)" } ?? "")
    return (window.name?.nickname == nil ? "\(window.app): \(base)" : window.label) + note
  }

  /// The note an App Bar item carries for a window the layout pushed off screen: nil when
  /// it is on screen, including a focused overflow window that shows over the work area.
  public static func overflowNote(_ window: WindowSummary) -> String? {
    window.overflowed && !window.active ? "Off screen" : nil
  }

  /// The Space-order position for `SpaceModel.reorder` when the item at `index` is dropped
  /// with its centre at `x`: how many other items' centres lie before it.
  public static func dropPosition(of index: Int, at x: CGFloat, centers: [CGFloat]) -> Int {
    centers.indices.filter { $0 != index && centers[$0] < x }.count
  }
}

/// Assign one suffix per window in Space order, before grouping or filtering.
struct WindowLabels {
  let bar: String
  let space: String

  private init(_ window: WindowSummary) {
    bar = AppBar.base(window)
    space = window.label
  }

  private enum Surface { case bar, space, detail }

  private struct Key: Hashable {
    let surface: Surface
    let text: String

    init(_ surface: Surface, _ text: String) {
      self.surface = surface
      self.text = WindowSummary.menuText(text)
    }
  }

  static func numbered<Result>(
    _ windows: [WindowSummary], render: (WindowSummary, WindowLabels, String) -> Result
  ) -> [Result] {
    if windows.count == 1 {
      return [render(windows[0], WindowLabels(windows[0]), "")]
    }
    // Reserve literal labels (including titles like "Doc (2)") on each surface.
    // Zero means unique; a repeat starts at one.
    var next: [Key: Int] = [:]
    let rows = windows.map { window in
      let labels = WindowLabels(window)
      let keys = [
        Key(.bar, labels.bar), Key(.space, labels.space),
        Key(.detail, AppBar.detailBase(window, base: labels.bar)),
      ]
      for key in keys { next[key] = next[key] == nil ? 0 : 1 }
      return (labels, keys)
    }
    return zip(windows, rows).map { window, row in
      let (labels, keys) = row
      var number = keys.reduce(0) { max($0, next[$1]!) }
      guard number > 0 else { return render(window, labels, "") }
      while true {
        let suffix = " (\(number))"
        let candidates = keys.map { Key($0.surface, $0.text + suffix) }
        if candidates.allSatisfy({ next[$0] == nil }) {
          for key in keys { next[key] = number + 1 }
          // Different long labels can converge after the menu shortens them.
          for key in candidates { next[key] = 0 }
          return render(window, labels, suffix)
        }
        number += 1
      }
    }
  }
}
