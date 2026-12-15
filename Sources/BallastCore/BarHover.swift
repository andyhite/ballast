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

  public static func action(
    at point: CGPoint, panel: CGRect, spaces: CGRect, apps: CGRect,
    visible: Bool, dismissing: Bool, engaged: Bool
  ) -> Self {
    if engaged { return .stay }
    let x = point.x - panel.minX
    let inside = x >= 0 && x < panel.width && point.y <= panel.maxY
    let stripTop = panel.minY + ScreenArea.barHeight
    let overBars =
      abs(x - panel.width / 2) <= panel.width * 0.15
      || (x >= spaces.minX && x <= spaces.maxX) || (x >= apps.minX && x <= apps.maxX)
    if visible {
      let keep = inside && point.y >= panel.minY - 12 && (point.y <= stripTop || overBars)
      return keep ? .stay : .hide
    }
    guard inside else { return .stay }
    if dismissing && point.y >= panel.minY && point.y <= stripTop { return .reveal }
    // Keep a usable target even when macOS hides its menu bar.
    return overBars && point.y >= min(stripTop, panel.maxY - 12) ? .reveal : .stay
  }
}
