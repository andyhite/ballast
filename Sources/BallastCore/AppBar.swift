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

  /// Nickname, then title, then app name. Number repeats in Space order.
  public static func labels(_ windows: [WindowSummary]) -> [String] {
    var seen: [String: Int] = [:]
    return windows.map { window in
      let title =
        window.name?.nickname ?? window.title.trimmingCharacters(in: .whitespacesAndNewlines)
      let label = title.isEmpty ? window.app : title
      let count = seen[label, default: 0] + 1
      seen[label] = count
      return count == 1 ? label : "\(label) (\(count))"
    }
  }

  /// Full text for help, VoiceOver and the compact Windows menu.
  public static func detail(_ window: WindowSummary, label: String) -> String {
    let note =
      (overflowNote(window).map { " — \($0)" } ?? "")
      + (window.stackDescription.map { " — \($0)" } ?? "")
    guard let nickname = window.name?.nickname else { return "\(window.app): \(label)\(note)" }
    // Keep the repeat number at the end so middle truncation can't hide it.
    let suffix = label == nickname ? "" : label.dropFirst(nickname.count)
    return "\(window.label)\(note)\(suffix)"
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
