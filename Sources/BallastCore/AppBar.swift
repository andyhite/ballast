import Foundation

/// What the App Bar shows and where a drag lands. Order is always the Space's.
public enum AppBar {
  /// One label per window, in order: its title, else its app's name. A label already used
  /// earlier gets " (2)", " (3)"…, so two windows of one app never read the same.
  public static func labels(_ windows: [(app: String, title: String)]) -> [String] {
    var seen: [String: Int] = [:]
    return windows.map { window in
      let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
      let label = title.isEmpty ? window.app : title
      let count = seen[label, default: 0] + 1
      seen[label] = count
      return count == 1 ? label : "\(label) (\(count))"
    }
  }

  /// The Space-order position for `SpaceModel.reorder` when the item at `index` is dropped
  /// with its centre at `x`: how many other items' centres lie before it.
  public static func dropPosition(of index: Int, at x: CGFloat, centers: [CGFloat]) -> Int {
    centers.indices.filter { $0 != index && centers[$0] < x }.count
  }
}
