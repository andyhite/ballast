import CoreGraphics

/// The outline around the window that has keyboard focus.
public enum FocusOutline {
  /// The focused window as Accessibility reports it now.
  public struct Focused: Sendable, Equatable {
    /// In a Space. Windows Ballast leaves alone (ignored apps, panels, its own) are not.
    public var managed: Bool
    /// Hidden by Ballast: on a Space no display shows, or no room in its layout.
    public var concealed: Bool
    public var minimized: Bool
    public var fullscreen: Bool
    /// Its actual frame read back from the app, in Accessibility coordinates.
    public var frame: CGRect?

    public init(
      managed: Bool, concealed: Bool = false, minimized: Bool = false, fullscreen: Bool = false,
      frame: CGRect?
    ) {
      self.managed = managed
      self.concealed = concealed
      self.minimized = minimized
      self.fullscreen = fullscreen
      self.frame = frame
    }
  }

  /// The frame to outline, or nil when the outline hides.
  public static func frame(of focused: Focused?) -> CGRect? {
    guard let focused, focused.managed, !focused.concealed, !focused.minimized,
      !focused.fullscreen, let frame = focused.frame, !frame.isEmpty
    else { return nil }
    return frame
  }

  /// Leave a clear point between the window edge and the inside of the stroke.
  public static let clearance: CGFloat = 1

  public static func ring(around frame: CGRect, width: CGFloat, primaryHeight: CGFloat) -> CGRect {
    let outset = width + clearance
    return ScreenArea.flip(frame, primaryHeight).insetBy(dx: -outset, dy: -outset)
  }

  /// The ring's stroke width: the configured width, two points wider under Increase Contrast.
  public static func width(_ thickness: CGFloat, increaseContrast: Bool) -> CGFloat {
    increaseContrast ? thickness + 2 : thickness
  }

  /// How far outside the window the middle of the ring's band lies. A centered stroke of
  /// `width` here covers the same band as the solid ring.
  public static func centerOutset(width: CGFloat) -> CGFloat { clearance + width / 2 }
}
