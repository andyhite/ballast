import CoreGraphics

/// Two side-by-side panes in a work area: `left` and `right` (the picker when no window is
/// given). Fixed windows keep their exact size, centered in their pane; every other pane fills
/// its half. Pure geometry: frames never overlap and nothing is resized past a minimum.
public struct CompareSplit: Equatable, Sendable {
  public var left: CGRect {
    place(leftFixed, in: CGRect(x: area.minX, y: area.minY, width: leftWidth, height: area.height))
  }

  public var right: CGRect {
    let pane = CGRect(
      x: area.minX + leftWidth + gap, y: area.minY,
      width: area.width - gap - leftWidth, height: area.height)
    return place(rightFixed, in: pane)
  }

  /// The center of the gap, independent of any slack around fixed windows.
  public var dividerX: CGFloat { area.minX + leftWidth + gap / 2 }
  /// The gap itself, full work-area height (zero width when there is no gap).
  package var dividerFrame: CGRect {
    CGRect(x: area.minX + leftWidth, y: area.minY, width: gap, height: area.height)
  }
  /// The left pane's share of the two panes' combined width (the gap excluded), 0...1.
  package var leftShare: CGFloat { leftWidth / (area.width - gap) }

  /// Where `dividerX` can travel; one point when a fixed window pins it.
  package var dividerXRange: ClosedRange<CGFloat> {
    (area.minX + range.lowerBound + gap / 2)...(area.minX + range.upperBound + gap / 2)
  }

  var leftIsFixed: Bool { leftFixed != nil }
  var minimumLeftWidth: CGFloat { range.lowerBound }

  let area: CGRect
  private let gap: CGFloat
  /// Exact size of a fixed window, nil for a pane that fills.
  private let leftFixed, rightFixed: CGSize?
  /// Allowed left pane widths, and the current one.
  private var range: ClosedRange<CGFloat>
  private var leftWidth: CGFloat

  public init(
    input: LayoutInput, left: WindowID, right: WindowID? = nil, fixed: Set<WindowID> = [],
    pickerMinimum: CGSize = LayoutGeometry.minimumTile
  ) throws(CompareRefusal) {
    guard left != right else { throw .duplicate }
    let (area, gap) = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)

    // Each pane: its minimum, and its exact size when fixed.
    func pane(_ id: WindowID?) throws(CompareRefusal) -> (min: CGSize, fixed: CGSize?) {
      guard let id else {
        try check(pickerMinimum)
        return (pickerMinimum, nil)
      }
      guard fixed.contains(id) else {
        let minimum = input.minimum(of: id)
        try check(minimum)
        return (minimum, nil)
      }
      guard let size = input.frames[id]?.size else { throw .invalidSize }
      try check(size)
      let declared = input.minimums[id] ?? .zero
      guard size.width >= declared.width, size.height >= declared.height else {
        throw .invalidSize
      }
      return (size, size)
    }
    func check(_ size: CGSize) throws(CompareRefusal) {
      guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
        throw .invalidSize
      }
    }

    let l = try pane(left)
    let r = try pane(right)
    guard max(l.min.height, r.min.height) <= area.height else { throw .tooShort }
    let room = area.width - gap
    let widest = room - r.min.width
    guard l.min.width <= widest else { throw .tooNarrow }

    // A lone fixed window pins the divider; the other pane fills.
    let range: ClosedRange<CGFloat>
    if l.fixed != nil, r.fixed == nil {
      range = l.min.width...l.min.width
    } else if r.fixed != nil, l.fixed == nil {
      range = widest...widest
    } else {
      range = l.min.width...widest
    }

    self.area = area
    self.gap = gap
    leftFixed = l.fixed
    rightFixed = r.fixed
    self.range = range
    leftWidth = min(max((room / 2).rounded(.down), range.lowerBound), range.upperBound)
  }

  /// A client can disclose a minimum only when asked to shrink. Keep it for this split.
  mutating func requireWidth(_ width: CGFloat, onLeft: Bool) throws(CompareRefusal) {
    let lower = onLeft ? max(width, range.lowerBound) : range.lowerBound
    let upper = onLeft ? range.upperBound : min(area.width - gap - width, range.upperBound)
    guard lower <= upper else { throw .tooNarrow }
    range = lower...upper
    leftWidth = min(max(leftWidth, lower), upper)
  }

  /// Moves the divider by `delta`, stopping at the panes' minimums.
  public mutating func resize(by delta: CGFloat) {
    guard delta.isFinite else { return }
    leftWidth = min(max(leftWidth + delta.rounded(), range.lowerBound), range.upperBound)
  }

  private func place(_ size: CGSize?, in pane: CGRect) -> CGRect {
    guard let size else { return pane }
    return CGRect(
      x: pane.minX + ((pane.width - size.width) / 2).rounded(.down),
      y: pane.minY + ((pane.height - size.height) / 2).rounded(.down),
      width: size.width, height: size.height)
  }
}
