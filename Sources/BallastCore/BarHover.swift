import CoreGraphics

/// Pointer coordinates are AppKit's (upward from the bottom of the display).
public enum BarHover: Equatable, Sendable {
  case reveal, hide, stay

  public static func action(
    at point: CGPoint, strip: CGRect, visible: Bool, dismissing: Bool, engaged: Bool
  ) -> Self {
    if engaged { return .stay }
    let inside = point.x >= strip.minX && point.x < strip.maxX && point.y <= strip.maxY
    if visible {
      return inside && point.y >= strip.minY - 12 ? .stay : .hide
    }
    let threshold = dismissing ? strip.minY : strip.maxY - 6
    return inside && point.y >= threshold ? .reveal : .stay
  }
}
