import CoreGraphics

/// A horizontal strip of columns, one tiled window each, in Space order. The work area is a
/// viewport onto the strip: it shows a run of whole columns and moves only as far as it must
/// to keep the focused column on screen. Columns outside the viewport go to `overflow`, to be
/// concealed like another Space's windows, so no column ever spills onto a neighbouring display.
public enum ScrollingLayout {
  /// A column's share of the work-area width until the user resizes it.
  static func defaultWidth(_ input: LayoutInput) -> CGFloat {
    CGFloat(min(max(input.preferences.scrollingWidth, 20), 100)) / 100
  }

  /// Column widths and the viewport. Widths belong to windows, so they follow reorders; the
  /// viewport is the first column it shows.
  public struct Sizing: Equatable, Sendable {
    /// Each resized column's share of the work-area width, by window. Missing means the
    /// preferred default width.
    public fileprivate(set) var widths: [WindowID: CGFloat] = [:]
    /// The viewport's first column, and its position for when that window leaves the Space.
    public fileprivate(set) var first: WindowID?
    fileprivate var position = 0

    public init() {}

    /// The viewport moved just enough to show `focus` (a tiled window; anything else leaves
    /// it put), then back over any empty space at the end of the strip. Widths of windows no
    /// longer tiled are dropped.
    public func scrolled(_ input: LayoutInput, focus: WindowID?) -> Sizing {
      let (area, gap) = LayoutGeometry.workArea(
        bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
      let tiled = input.tiled
      var result = self
      result.widths = widths.filter { tiled.contains($0.key) }
      guard !tiled.isEmpty else {
        (result.first, result.position) = (nil, 0)
        return result
      }
      let lengths = columns(input, area: area, gap: gap)
      let fit = { (start: Int) in
        LayoutGeometry.fitCount(area.width, minimums: Array(lengths[start...]), gap: gap)
      }
      var start = first.flatMap(tiled.firstIndex(of:)) ?? min(position, tiled.count - 1)
      if let focus, let f = tiled.firstIndex(of: focus) {
        if input.preferences.scrollingFocusFirst {
          start = f
        } else if f < start {
          start = f
        } else if f >= start + fit(start) {
          start = f
          while start > 0, start - 1 + fit(start - 1) > f { start -= 1 }
        }
      }
      // Stepping back never drops a column on the right, so the focused one stays shown.
      while start > 0, start - 1 + fit(start - 1) >= start + fit(start) { start -= 1 }
      (result.first, result.position) = (tiled[start], start)
      return result
    }

    /// Column widths in points for the tiled windows: each window's share of `area`, counting
    /// one gap per column so shares adding up to 1 fill it exactly; at least the window's
    /// minimum and at most the whole width. Boundaries round from running totals along the
    /// strip, as `LayoutGeometry.split` does, so the remainder of an odd split goes to one
    /// column instead of every column rounding up past the work area.
    fileprivate func columns(_ input: LayoutInput, area: CGRect, gap: CGFloat) -> [CGFloat] {
      let span = area.width + gap
      // Snap off float noise first so a share stored from whole points keeps its exact width.
      let boundary = { (x: CGFloat) in ((x * 1024).rounded() / 1024).rounded() }
      var end: CGFloat = 0
      return input.tiled.map { window in
        let start = boundary(end)
        end += (widths[window] ?? defaultWidth(input)) * span
        let share = boundary(end) - start - gap
        return min(max(share, input.minimum(of: window).width), area.width)
      }
    }
  }

  /// Places the columns the viewport shows, left to right from the work area's left edge;
  /// the rest overflow in Space order.
  public static func arrange(
    _ input: LayoutInput, sizing: Sizing = Sizing(), focus: WindowID? = nil
  ) -> Arrangement {
    let (start, gap) = LayoutGeometry.arrangement(floating: input)
    var result = start
    let tiled = input.tiled
    let sizing = sizing.scrolled(input, focus: focus)
    guard let first = sizing.first, let s = tiled.firstIndex(of: first) else { return result }
    let area = result.workArea
    let lengths = sizing.columns(input, area: area, gap: gap)
    let count = LayoutGeometry.fitCount(area.width, minimums: Array(lengths[s...]), gap: gap)
    var x = area.minX
    if input.preferences.scrollingCenter {
      let used = lengths[s..<(s + count)].reduce(0, +) + gap * CGFloat(count - 1)
      x += ((area.width - used) / 2).rounded(.down)
    }
    for i in s..<(s + count) {
      result.tiles.append(
        WindowFrame(tiled[i], CGRect(x: x, y: area.minY, width: lengths[i], height: area.height)))
      x += lengths[i] + gap
    }
    result.overflow = Array(tiled[..<s] + tiled[(s + count)...])
    return result
  }

  /// Widens `window`'s column by `delta` points (negative narrows), kept between its minimum
  /// and the work-area width. Unchanged for a window that is not tiled.
  public static func resize(
    _ sizing: Sizing, _ input: LayoutInput, window: WindowID, by delta: CGFloat
  ) -> Sizing {
    let (area, gap) = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    guard delta.isFinite, area.width > 0, let i = input.tiled.firstIndex(of: window) else {
      return sizing
    }
    let current = sizing.columns(input, area: area, gap: gap)[i]
    let width = min(max(current + delta.rounded(), input.minimum(of: window).width), area.width)
    var result = sizing
    result.widths[window] = (width + gap) / (area.width + gap)
    return result
  }
}
