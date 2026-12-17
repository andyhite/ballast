import CoreGraphics

/// A horizontal row of columns, one tiled window each, in Space order, built around the
/// focused column. Every column keeps its own width; the row slides by one offset that puts
/// the focused column whole in the middle, so the windows beside it show as strips of what
/// comes next. A column can hang off an open edge. At a shared edge only a direct neighbour
/// can stack behind the focused column, and only if it leaves the opposite strip clear.
/// Other crossing columns and those entirely off the work area go to `overflow`, to be
/// concealed like another Space's windows. When every column fits, all show in full.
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
      if !widths.isEmpty {
        let members = input.sizingOrder ?? tiled
        result.widths = widths.filter {
          !input.floating.contains($0.key) && members.contains($0.key)
        }
      }
      guard !tiled.isEmpty else {
        (result.anchor, result.position) = (nil, 0)
        return result
      }
      var index = anchor.flatMap(tiled.firstIndex(of:)) ?? min(position, tiled.count - 1)
      if let focus, let f = tiled.firstIndex(of: focus) { index = f }
      (result.anchor, result.position) = (tiled[index], index)
      return result
    }

    mutating func replace(_ old: WindowID, with window: WindowID) {
      widths[window] = widths.removeValue(forKey: old)
      if anchor == old { anchor = window }
    }

    mutating func forget(_ window: WindowID) {
      widths[window] = nil
      if anchor == window { anchor = nil }
    }

    /// An anchor requests the tile width itself; only ordinary column shares include a gap.
    /// Clamp each column independently to its minimum and the work area, never to the space
    /// left by the other columns. Boundaries round from running totals along the
    /// strip, as `LayoutGeometry.split` does, so the remainder of an odd split goes to one
    /// column instead of every column rounding up past the work area.
    fileprivate func columns(_ input: LayoutInput, area: CGRect, gap: CGFloat) -> [CGFloat] {
      let span = area.width + gap
      // Snap off float noise first so a share stored from whole points keeps its exact width.
      let boundary = { (x: CGFloat) in ((x * 1024).rounded() / 1024).rounded() }
      var end: CGFloat = 0
      return input.tiled.map { window in
        let start = boundary(end)
        if let width = input.anchors[window]?.width {
          end += width * area.width + gap
        } else {
          end += (widths[window] ?? defaultWidth(input)) * span
        }
        let share = boundary(end) - start - gap
        return min(max(share, input.minimum(of: window).width), area.width)
      }
    }
  }

  /// Places the row with the anchor column whole: centred, or at the left edge with
  /// `scrollingFocusFirst`, then moved back toward the middle so neither end of the row
  /// leaves blank space. Neighbours show as strips (see the type); the rest overflow in
  /// Space order. Every column in full when they all fit.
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
    var positions: [CGFloat] = []
    var row: CGFloat = -gap
    for length in lengths {
      positions.append(row + gap)
      row += gap + length
    }
    let offset: CGFloat
    if row <= area.width {
      offset = input.preferences.scrollingCenter ? ((area.width - row) / 2).rounded(.down) : 0
    } else {
      let lead =
        input.preferences.scrollingFocusFirst ? 0 : ((area.width - lengths[a]) / 2).rounded(.down)
      offset = min(max(lead - positions[a], area.width - row), 0)
    }
    // A pinned neighbour may reach under the focus, but not into the opposite column.
    let focusStart = offset + positions[a]
    let rightStart = focusStart + lengths[a] + gap
    // If both neighbours need pinning, give the first one in Space order priority.
    let rightCrosses =
      input.displayRight && a + 1 < tiled.count && rightStart + lengths[a + 1] > area.width
    var leftEnd = focusStart - gap
    for (i, window) in tiled.enumerated() {
      var lead = offset + positions[i]
      let pinLeft = input.displayLeft && lead < 0
      let pinRight = input.displayRight && lead + lengths[i] > area.width
      guard lead < area.width, lead + lengths[i] > 0,
        !pinLeft || (i == a - 1 && (rightCrosses || lengths[i] <= rightStart)),
        !pinRight || (i == a + 1 && area.width - lengths[i] >= leftEnd)
      else {
        result.overflow.append(window)
        continue
      }
      if pinLeft || pinRight {
        lead = pinLeft ? 0 : area.width - lengths[i]
        if pinLeft { leftEnd = lengths[i] }
        result.raised = anchor
      }
      let frame = CGRect(x: area.minX + lead, y: area.minY, width: lengths[i], height: area.height)
      result.tiles.append(WindowFrame(window, frame))
      if let preference = input.anchors[window] {
        let width = preference.width.map {
          LayoutGeometry.AnchorSpan(
            origin: frame.minX, length: frame.width, requested: $0 * area.width,
            minimum: input.minimum(of: window).width)
        }
        result.anchorOutcomes[window] = preference.outcome(
          in: area.size, frame: frame, width: width)
      }
    }
    return result
  }

  /// Widens `window`'s column by `delta` points (negative narrows), kept between its minimum
  /// and the work-area width. Unchanged for a window that is not tiled.
  public static func resize(
    _ sizing: Sizing, _ input: LayoutInput, window: WindowID, by delta: CGFloat,
    resized: (_ before: CGFloat, _ fraction: CGFloat) -> Void = { _, _ in }
  ) -> Sizing {
    let (area, gap) = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    guard delta.isFinite, area.width > 0, let i = input.tiled.firstIndex(of: window) else {
      return sizing
    }
    let current = sizing.columns(input, area: area, gap: gap)[i]
    let width = min(max(current + delta.rounded(), input.minimum(of: window).width), area.width)
    guard width != current else { return sizing }
    resized(current, width / area.width)
    var result = sizing
    result.widths[window] = (width + gap) / (area.width + gap)
    return result
  }
}
