import CoreGraphics

/// A horizontal strip of columns, one tiled window each, in Space order, built around the
/// focused column. That column is always whole; the windows beside it stay on screen as strips
/// that fill the rest of the work area, so the user sees what comes next. Only columns further
/// out go to `overflow`, to be concealed like another Space's windows, so no column ever spills
/// onto a neighbouring display. When every column fits, all of them show in full.
public enum ScrollingLayout {
  /// A column's share of the work-area width until the user resizes it.
  static func defaultWidth(_ input: LayoutInput) -> CGFloat {
    CGFloat(min(max(input.preferences.scrollingWidth, 20), 100)) / 100
  }

  /// Column widths and the column the strip is built around. Widths belong to windows, so
  /// they follow reorders.
  public struct Sizing: Equatable, Sendable {
    /// Each resized column's share of the work-area width, by window. Missing means the
    /// preferred default width.
    public fileprivate(set) var widths: [WindowID: CGFloat] = [:]
    /// The focused column, and its position for when that window leaves the Space.
    public fileprivate(set) var anchor: WindowID?
    fileprivate var position = 0

    public init() {}

    /// The anchor moved to `focus` (a tiled window; anything else leaves it put). Widths of
    /// windows no longer tiled are dropped.
    public func scrolled(_ input: LayoutInput, focus: WindowID?) -> Sizing {
      let tiled = input.tiled
      var result = self
      result.widths = widths.filter { tiled.contains($0.key) }
      guard !tiled.isEmpty else {
        (result.anchor, result.position) = (nil, 0)
        return result
      }
      var index = anchor.flatMap(tiled.firstIndex(of:)) ?? min(position, tiled.count - 1)
      if let focus, let f = tiled.firstIndex(of: focus) { index = f }
      (result.anchor, result.position) = (tiled[index], index)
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

  /// Places the anchor column whole with a strip of each neighbour beside it, each filling
  /// the space from the gap beside the anchor to the work area's edge; the rest overflow in
  /// Space order. A neighbour whose strip would be narrower than its minimum is dropped, and
  /// the strip on the other side then takes the room. Every column in full when they all fit.
  public static func arrange(
    _ input: LayoutInput, sizing: Sizing = Sizing(), focus: WindowID? = nil
  ) -> Arrangement {
    let (start, gap) = LayoutGeometry.arrangement(floating: input)
    var result = start
    let tiled = input.tiled
    let sizing = sizing.scrolled(input, focus: focus)
    guard let anchor = sizing.anchor, let a = tiled.firstIndex(of: anchor) else { return result }
    let area = result.workArea
    let lengths = sizing.columns(input, area: area, gap: gap)
    var shown: [(index: Int, x: CGFloat, width: CGFloat)] = []
    if LayoutGeometry.fitCount(area.width, minimums: lengths, gap: gap) == tiled.count {
      var x = area.minX
      if input.preferences.scrollingCenter {
        let used = lengths.reduce(0, +) + gap * CGFloat(tiled.count - 1)
        x += ((area.width - used) / 2).rounded(.down)
      }
      for (i, length) in lengths.enumerated() {
        shown.append((i, x, length))
        x += length + gap
      }
    } else {
      let fits = { (i: Int, room: CGFloat) in room >= input.minimum(of: tiled[i]).width }
      let before = a > 0 ? a - 1 : nil
      let after = a + 1 < tiled.count ? a + 1 : nil
      // What two strips share once the anchor and the gap on each side of it are placed.
      let room = area.width - lengths[a] - 2 * gap
      let left = (room / 2).rounded(.down)
      var x = area.minX
      var strips: [(index: Int, x: CGFloat, width: CGFloat)] = []
      if let before, let after, !input.preferences.scrollingFocusFirst,
        fits(before, left), fits(after, room - left)
      {
        x += left + gap
        let at = x + lengths[a] + gap
        strips = [(before, area.minX, left), (after, at, area.maxX - at)]
      } else if let after, fits(after, room + gap) {
        strips = [(after, x + lengths[a] + gap, room + gap)]
      } else if let before, fits(before, room + gap) {
        x = area.maxX - lengths[a]
        strips = [(before, area.minX, x - gap - area.minX)]
      } else if input.preferences.scrollingCenter {
        x += ((area.width - lengths[a]) / 2).rounded(.down)
      }
      shown = (strips + [(a, x, lengths[a])]).sorted { $0.index < $1.index }
    }
    for column in shown {
      result.tiles.append(
        WindowFrame(
          tiled[column.index],
          CGRect(x: column.x, y: area.minY, width: column.width, height: area.height)))
    }
    let on = Set(shown.map(\.index))
    result.overflow = tiled.indices.filter { !on.contains($0) }.map { tiled[$0] }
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
