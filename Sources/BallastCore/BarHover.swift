import CoreGraphics

extension ScreenArea {
  /// The slide passes over the menu bar, but the islands still land in the original strip.
  public func barPanel(autoHide: Bool) -> CGRect? {
    guard autoHide, let bar else { return bar }
    return CGRect(x: bar.minX, y: frame.minY, width: bar.width, height: bar.maxY - frame.minY)
  }
}

/// Pointer coordinates are AppKit's (upward from the bottom of the display).
public enum BarHover: Equatable, Sendable {
  case reveal, hide, stay

  public static let islandSpacing: CGFloat = 12

  public static func action(
    at point: CGPoint, panel: CGRect, spaces: CGRect, apps: CGRect,
    visible: Bool, dismissing: Bool, engaged: Bool
  ) -> Self {
    if engaged { return .stay }
    let x = point.x - panel.minX
    let inside = x >= 0 && x < panel.width && point.y <= panel.maxY
    let stripTop = panel.minY + ScreenArea.barHeight
    func covers(_ bounds: CGRect) -> Bool {
      guard !bounds.isEmpty else { return false }
      let margin = bounds.width * 0.15
      return x >= bounds.minX - margin && x <= bounds.maxX + margin
    }
    // Adjacent islands share one symmetric margin. Don't bridge the gap in Edges placement.
    let adjacent = apps.minX - spaces.maxX <= islandSpacing
    let overBars = adjacent ? covers(spaces.union(apps)) : covers(spaces) || covers(apps)
    guard inside && overBars else { return visible ? .hide : .stay }
    if visible { return point.y >= panel.minY - 12 ? .stay : .hide }
    if dismissing && point.y >= panel.minY { return .reveal }
    // Keep a usable target even when macOS hides its menu bar.
    return point.y >= min(stripTop, panel.maxY - 12) ? .reveal : .stay
  }
}
