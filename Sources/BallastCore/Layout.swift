import CoreGraphics

// All rectangles are screen coordinates with a top-left origin and y growing down, as the
// Accessibility API uses them. A window's title bar is at its frame's minY.

/// Space reserved at each edge of a display (menu bar, Ballast's bars).
public struct EdgeInsets: Equatable, Sendable {
  public var top, left, bottom, right: CGFloat

  public init(top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) {
    (self.top, self.left, self.bottom, self.right) = (top, left, bottom, right)
  }
}

/// Everything a layout reads. Layouts never change membership or order; they only place it.
public struct LayoutInput: Equatable, Sendable {
  /// The display's visible frame.
  public var bounds: CGRect
  public var reserved: EdgeInsets
  /// Space around and between tiles.
  public var gap: CGFloat
  /// Space order, floating windows included.
  public var windows: [WindowID]
  /// Windows the user floated; they keep their own frames in every layout.
  public var floating: Set<WindowID>
  /// Smallest size each window accepts, where known.
  public var minimums: [WindowID: CGSize]
  /// Current frames, where known. Floating windows keep theirs.
  public var frames: [WindowID: CGRect]

  public init(
    bounds: CGRect, reserved: EdgeInsets = EdgeInsets(), gap: CGFloat = 0,
    windows: [WindowID], floating: Set<WindowID> = [], minimums: [WindowID: CGSize] = [:],
    frames: [WindowID: CGRect] = [:]
  ) {
    self.bounds = bounds
    self.reserved = reserved
    self.gap = gap
    self.windows = windows
    self.floating = floating
    self.minimums = minimums
    self.frames = frames
  }

  /// Windows the Space layout places, in Space order.
  public var tiled: [WindowID] { windows.filter { !floating.contains($0) } }

  /// The declared minimum, raised to `LayoutGeometry.minimumTile` and rounded up to whole points.
  public func minimum(of window: WindowID) -> CGSize {
    let declared = minimums[window] ?? .zero
    return CGSize(
      width: max(declared.width, LayoutGeometry.minimumTile.width).rounded(.up),
      height: max(declared.height, LayoutGeometry.minimumTile.height).rounded(.up))
  }
}

public struct WindowFrame: Equatable, Sendable {
  public let window: WindowID
  public let frame: CGRect

  public init(_ window: WindowID, _ frame: CGRect) {
    self.window = window
    self.frame = frame
  }
}

/// Where a layout put every window of a Space. Each window appears exactly once:
/// as a tile, a float, or in `overflow` when it cannot fit.
public struct Arrangement: Equatable, Sendable {
  public let workArea: CGRect
  /// Tiled windows on screen, in Space order.
  public var tiles: [WindowFrame] = []
  /// Floating windows, in Space order.
  public var floats: [WindowFrame] = []
  /// Tiled windows that do not fit, in Space order. They are off screen until focused.
  public var overflow: [WindowID] = []

  public init(workArea: CGRect) { self.workArea = workArea }

  /// Where `window` is shown when it gets focus. An overflow window is revealed over the
  /// whole work area, so focus can always reach it.
  public func frame(revealing window: WindowID) -> CGRect? {
    if let tile = (tiles + floats).first(where: { $0.window == window }) { return tile.frame }
    return overflow.contains(window) ? workArea : nil
  }
}

/// Sizing rules shared by every layout.
public enum LayoutGeometry {
  /// Smallest tile a window gets when it declares no larger minimum.
  public static let minimumTile = CGSize(width: 40, height: 40)
  /// Reserved insets are dropped when they would leave less than this, so bars never
  /// squeeze windows into an unusable strip.
  public static let minimumWorkArea = CGSize(width: 200, height: 150)
  /// Height of a title bar that must stay on screen for a floating window to be reachable.
  public static let titleBar: CGFloat = 28
  /// Width of a floating window that must stay on screen for it to be reachable.
  public static let visibleWidth: CGFloat = 80

  /// The rectangle tiles fill and the gap between them: `bounds` minus reserved insets
  /// and the outer gap, on whole points. The gap shrinks on tiny displays.
  public static func workArea(bounds: CGRect, reserved: EdgeInsets, gap: CGFloat)
    -> (area: CGRect, gap: CGFloat)
  {
    let full = bounds.standardized
    var r = CGRect(
      x: full.minX + reserved.left, y: full.minY + reserved.top,
      width: full.width - reserved.left - reserved.right,
      height: full.height - reserved.top - reserved.bottom)
    if r.width < minimumWorkArea.width || r.height < minimumWorkArea.height { r = full }
    let gap = max(0, min(gap, (min(r.width, r.height) / 8).rounded(.down))).rounded(.down)
    let minX = (r.minX + gap).rounded(.up)
    let minY = (r.minY + gap).rounded(.up)
    let area = CGRect(
      x: minX, y: minY,
      width: max(0, (r.maxX - gap).rounded(.down) - minX),
      height: max(0, (r.maxY - gap).rounded(.down) - minY))
    return (area, gap)
  }

  /// How many leading items, with these minimum lengths, fit in `length` with `gap`
  /// between them. At least one when there is any item: it gets the whole length.
  public static func fitCount(_ length: CGFloat, minimums: [CGFloat], gap: CGFloat) -> Int {
    var used: CGFloat = 0
    for (i, m) in minimums.enumerated() {
      used += (i == 0 ? 0 : gap) + m
      if used > length { return max(i, 1) }
    }
    return minimums.count
  }

  /// Splits `length` starting at `origin` into one segment per item, with `gap` between.
  /// Space follows `weights` (default equal), but no segment is shorter than its minimum
  /// while the minimums fit. Boundaries are rounded from running totals, so segments are
  /// whole points, never overlap and always end exactly at `origin + length`.
  /// Callers drop the items `fitCount` rejects first.
  public static func split(
    origin: CGFloat, length: CGFloat, minimums: [CGFloat], weights: [CGFloat]? = nil,
    gap: CGFloat
  ) -> [(origin: CGFloat, length: CGFloat)] {
    let n = minimums.count
    guard n > 0 else { return [] }
    let weights = (weights ?? Array(repeating: 1, count: n)).map { max($0, 0.0001) }
    let total = max(0, length - gap * CGFloat(n - 1))
    var sizes = [CGFloat](repeating: 0, count: n)
    if minimums.reduce(0, +) >= total {
      // Not even the minimums fit: share in proportion to them.
      let sum = max(minimums.reduce(0, +), 1)
      for i in 0..<n { sizes[i] = total * minimums[i] / sum }
    } else {
      // Water-fill: pin anything under its minimum, share the rest by weight.
      var pinned = Set<Int>()
      while true {
        let free = total - pinned.reduce(0) { $0 + minimums[$1] }
        let weight = (0..<n).filter { !pinned.contains($0) }.reduce(0) { $0 + weights[$1] }
        var changed = false
        for i in 0..<n {
          if pinned.contains(i) {
            sizes[i] = minimums[i]
            continue
          }
          sizes[i] = free * weights[i] / weight
          if sizes[i] < minimums[i] {
            pinned.insert(i)
            changed = true
          }
        }
        if !changed { break }
      }
    }
    var result: [(origin: CGFloat, length: CGFloat)] = []
    var running: CGFloat = 0
    for (i, size) in sizes.enumerated() {
      let start = (origin + running).rounded()
      running += size
      let end = i == n - 1 ? origin + total : (origin + running).rounded()
      result.append((start + gap * CGFloat(i), end - start))
    }
    return result
  }

  /// Leaves a reachable floating frame alone. Otherwise shrinks it to the work area and
  /// moves it fully inside. Reachable means its title bar is inside the work area
  /// vertically and enough of its width is on screen to grab. A missing or empty frame
  /// is centered.
  public static func reachable(_ frame: CGRect?, in area: CGRect, minimum: CGSize) -> CGRect {
    guard let frame = frame?.standardized, frame.width > 0, frame.height > 0 else {
      let size = CGSize(
        width: min(area.width, max(minimum.width, (area.width * 0.6).rounded())),
        height: min(area.height, max(minimum.height, (area.height * 0.6).rounded())))
      return CGRect(
        x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
        width: size.width, height: size.height)
    }
    let overlap = min(frame.maxX, area.maxX) - max(frame.minX, area.minX)
    if frame.minY >= area.minY, frame.minY + titleBar <= area.maxY,
      overlap >= min(frame.width, visibleWidth)
    {
      return frame
    }
    let width = min(frame.width, area.width)
    let height = min(frame.height, area.height)
    return CGRect(
      x: min(max(frame.minX, area.minX), area.maxX - width),
      y: min(max(frame.minY, area.minY), area.maxY - height), width: width, height: height)
  }

  /// Starts an arrangement with every floating window placed reachably.
  static func arrangement(floating input: LayoutInput) -> (Arrangement, gap: CGFloat) {
    let (area, gap) = workArea(bounds: input.bounds, reserved: input.reserved, gap: input.gap)
    var result = Arrangement(workArea: area)
    result.floats = input.windows.filter(input.floating.contains).map {
      WindowFrame($0, reachable(input.frames[$0], in: area, minimum: input.minimum(of: $0)))
    }
    return (result, gap)
  }
}

/// One primary tile on the left and a column of the remaining tiles on the right.
public enum StackLayout {
  /// `primaryRatio` is the primary tile's share of the width (clamped so both sides keep
  /// their minimums). Secondary windows that do not fit the column overflow.
  public static func arrange(_ input: LayoutInput, primaryRatio: CGFloat = 0.5) -> Arrangement {
    let (start, gap) = LayoutGeometry.arrangement(floating: input)
    var result = start
    let area = result.workArea
    let tiled = input.tiled
    guard let primary = tiled.first else { return result }
    let primaryMin = input.minimum(of: primary)

    // Fill the column in order; a window that cannot fit beside the primary overflows.
    var column: [WindowID] = []
    var usedHeight: CGFloat = 0
    var columnMinWidth: CGFloat = 0
    for window in tiled.dropFirst() {
      let m = input.minimum(of: window)
      let height = usedHeight + (column.isEmpty ? 0 : gap) + m.height
      let width = max(columnMinWidth, m.width)
      if height <= area.height, primaryMin.width + gap + width <= area.width {
        column.append(window)
        usedHeight = height
        columnMinWidth = width
      } else {
        result.overflow.append(window)
      }
    }

    guard !column.isEmpty else {
      result.tiles = [WindowFrame(primary, area)]
      return result
    }
    let ratio = primaryRatio.isFinite ? min(max(primaryRatio, 0), 1) : 0.5
    let widths = LayoutGeometry.split(
      origin: area.minX, length: area.width, minimums: [primaryMin.width, columnMinWidth],
      weights: [ratio, 1 - ratio], gap: gap)
    result.tiles = [
      WindowFrame(
        primary,
        CGRect(x: widths[0].origin, y: area.minY, width: widths[0].length, height: area.height))
    ]
    let heights = LayoutGeometry.split(
      origin: area.minY, length: area.height, minimums: column.map { input.minimum(of: $0).height },
      gap: gap)
    for (window, h) in zip(column, heights) {
      result.tiles.append(
        WindowFrame(
          window,
          CGRect(x: widths[1].origin, y: h.origin, width: widths[1].length, height: h.length)))
    }
    return result
  }
}

/// Every window keeps the frame the user gave it, moved only to stay reachable.
public enum FloatingLayout {
  public static func arrange(_ input: LayoutInput) -> Arrangement {
    var all = input
    all.floating = Set(input.windows)
    return LayoutGeometry.arrangement(floating: all).0
  }
}
