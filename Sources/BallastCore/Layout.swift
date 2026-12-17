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
  /// Space between tiles.
  public var gap: CGFloat
  private var outerOverride: CGFloat?
  /// Space between tiles and the display edge or reserved bars. Follows `gap` until set.
  public var outerGap: CGFloat {
    get { outerOverride ?? gap }
    set { outerOverride = newValue }
  }
  /// Space order, floating windows included.
  public var windows: [WindowID]
  /// During a tiled pass, every stack member addresses the original target's slot.
  var tileIDs: [WindowID: WindowID] = [:]
  /// Full slot order, including floats, when the pass omits members of the Space.
  var sizingOrder: [WindowID]?

  public func tileID(for window: WindowID) -> WindowID { tileIDs[window] ?? window }

  /// Windows the user floated; they keep their own frames in every layout.
  public var floating: Set<WindowID>
  /// Smallest size each window accepts, where known.
  public var minimums: [WindowID: CGSize]
  /// Live preferences, projected onto tile IDs during a grouped layout pass.
  public var anchors: [WindowID: WindowAnchor] = [:]
  /// A divider's intended share before competing requests are fitted again.
  var resize: AnchorResize?
  /// Current frames, where known. Floating windows keep theirs.
  public var frames: [WindowID: CGRect]
  /// Per-layout settings.
  public var preferences: LayoutPreferences
  /// Another display touches this one's left or right edge. Scrolling keeps columns from
  /// crossing such an edge; past an open edge they may hang off the display.
  public var displayLeft = false
  public var displayRight = false

  public init(
    bounds: CGRect, reserved: EdgeInsets = EdgeInsets(), gap: CGFloat = 0,
    outerGap: CGFloat? = nil,
    windows: [WindowID], floating: Set<WindowID> = [], minimums: [WindowID: CGSize] = [:],
    frames: [WindowID: CGRect] = [:], preferences: LayoutPreferences = LayoutPreferences()
  ) {
    self.bounds = bounds
    self.reserved = reserved
    self.gap = gap
    self.outerOverride = outerGap
    self.windows = windows
    self.floating = floating
    self.minimums = minimums
    self.frames = frames
    self.preferences = preferences
  }

  /// Windows the Space layout places, in Space order.
  public var tiled: [WindowID] { windows.filter { !floating.contains($0) } }

  var sizingTiles: [WindowID] { (sizingOrder ?? windows).filter { !floating.contains($0) } }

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
  public internal(set) var anchorOutcomes: [WindowID: WindowAnchor.Outcome] = [:]
  /// Floating windows, in Space order.
  public var floats: [WindowFrame] = []
  /// Tiled windows that do not fit, in Space order. They are off screen until focused.
  public var overflow: [WindowID] = []
  /// The window that must be in front where windows overlap: Monocle's shown window (or the
  /// Space's focused float over it) or a maximized one. Nil when nothing overlaps. Stacking
  /// only: it never decides which app is active.
  public var raised: WindowID?

  public init(workArea: CGRect) { self.workArea = workArea }

  /// Where `window` is shown when it gets focus. An overflow window is revealed over the
  /// whole work area, so focus can always reach it.
  public func frame(revealing window: WindowID) -> CGRect? {
    if let tile = (tiles + floats).first(where: { $0.window == window }) { return tile.frame }
    return overflow.contains(window) ? workArea : nil
  }

  /// Which of a pass's `raised` windows to bring forward within their own display, without
  /// activating anything. A pass never activates an app: only an explicit focus or Space
  /// switch does. It skips the `focused` window (already in front) and every other window of
  /// its app, since raising one of those moves the app's key window away from the user.
  public static func restack(_ raised: [WindowID], focused: WindowID?) -> [WindowID] {
    raised.filter { $0.pid != focused?.pid }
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

  /// Whether `bounds` minus `reserved` leaves at least `minimumWorkArea`.
  public static func keepsReserved(bounds: CGRect, reserved: EdgeInsets) -> Bool {
    let full = bounds.standardized
    return full.width - reserved.left - reserved.right >= minimumWorkArea.width
      && full.height - reserved.top - reserved.bottom >= minimumWorkArea.height
  }

  /// The rectangle tiles fill and the gap between them: `bounds` minus reserved insets
  /// and the outer gap, on whole points. The gap shrinks on tiny displays.
  public static func workArea(
    bounds: CGRect, reserved: EdgeInsets, gap: CGFloat, outerGap: CGFloat? = nil
  ) -> (area: CGRect, gap: CGFloat) {
    let full = bounds.standardized
    var r = CGRect(
      x: full.minX + reserved.left, y: full.minY + reserved.top,
      width: full.width - reserved.left - reserved.right,
      height: full.height - reserved.top - reserved.bottom)
    if !keepsReserved(bounds: full, reserved: reserved) { r = full }
    let limit = (min(r.width, r.height) / 8).rounded(.down)
    let outer = max(0, min(outerGap ?? gap, limit)).rounded(.down)
    let gap = max(0, min(gap, limit)).rounded(.down)
    let minX = (r.minX + outer).rounded(.up)
    let minY = (r.minY + outer).rounded(.up)
    let area = CGRect(
      x: minX, y: minY,
      width: max(0, (r.maxX - outer).rounded(.down) - minX),
      height: max(0, (r.maxY - outer).rounded(.down) - minY))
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

  static func centered(_ size: CGSize, in area: CGRect) -> CGRect {
    CGRect(
      x: area.minX + ((area.width - size.width) / 2).rounded(),
      y: area.minY + ((area.height - size.height) / 2).rounded(),
      width: size.width, height: size.height)
  }

  /// Leaves a reachable floating frame alone. Otherwise shrinks it to the work area and
  /// moves it fully inside. Reachable means its title bar is inside the work area
  /// vertically and enough of its width is on screen to grab; with `floatingKeepInside`, the whole
  /// frame must be inside. A missing or empty frame is centered.
  public static func reachable(
    _ frame: CGRect?, in area: CGRect, minimum: CGSize, preferences: LayoutPreferences = .init()
  ) -> CGRect {
    guard let frame = frame?.standardized, frame.width > 0, frame.height > 0 else {
      let size = CGSize(
        width: min(area.width, max(minimum.width, (area.width * 0.6).rounded())),
        height: min(area.height, max(minimum.height, (area.height * 0.6).rounded())))
      return centered(size, in: area)
    }
    let overlap = min(frame.maxX, area.maxX) - max(frame.minX, area.minX)
    if preferences.floatingKeepInside
      ? area.contains(frame)
      : frame.minY >= area.minY && frame.minY + titleBar <= area.maxY
        && overlap >= min(frame.width, visibleWidth)
    {
      return frame
    }
    let width = min(frame.width, area.width)
    let height = min(frame.height, area.height)
    if preferences.floatingCenterOnRecovery {
      return centered(CGSize(width: width, height: height), in: area)
    }
    return CGRect(
      x: min(max(frame.minX, area.minX), area.maxX - width),
      y: min(max(frame.minY, area.minY), area.maxY - height), width: width, height: height)
  }

  /// `frame` grown by `delta` along `axis` (`.columns` is width), keeping its top-left corner,
  /// at least `minimum` (as far as `area` allows) and at most `area`. A frame that would grow
  /// past the area's far edge moves back inside it.
  public static func resized(
    _ frame: CGRect, axis: GridLayout.Axis, by delta: CGFloat, minimum: CGSize, in area: CGRect
  ) -> CGRect {
    var r = frame.standardized
    if axis == .columns {
      r.size.width = min(max(r.width + delta.rounded(), min(minimum.width, area.width)), area.width)
      if r.maxX > area.maxX { r.origin.x = max(area.minX, area.maxX - r.width) }
    } else {
      r.size.height = min(
        max(r.height + delta.rounded(), min(minimum.height, area.height)), area.height)
      if r.maxY > area.maxY { r.origin.y = max(area.minY, area.maxY - r.height) }
    }
    return r
  }

  /// Starts an arrangement with every floating window placed reachably.
  static func arrangement(floating input: LayoutInput) -> (Arrangement, gap: CGFloat) {
    let (area, gap) = workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    var result = Arrangement(workArea: area)
    result.floats = input.windows.filter(input.floating.contains).map {
      let frame = reachable(
        input.frames[$0], in: area, minimum: input.minimum(of: $0),
        preferences: input.preferences)
      result.anchorOutcomes[$0] = input.anchors[$0]?.outcome(in: area.size, frame: frame)
      return WindowFrame($0, frame)
    }
    return (result, gap)
  }
}

/// One primary tile beside a column of the remaining tiles.
public enum StackLayout {
  /// `primaryRatio` is the primary tile's share of the width (clamped so both sides keep
  /// their minimums). Secondary windows that do not fit the column overflow.
  public static func arrange(_ input: LayoutInput, primaryRatio: CGFloat? = nil) -> Arrangement {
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
      result.anchorOutcomes[primary] = input.anchors[primary]?.outcome(
        in: area.size, frame: area, width: nil, height: nil)
      return result
    }
    let primaryRatio = primaryRatio ?? CGFloat(input.preferences.stackWidth) / 100
    let ratio = primaryRatio.isFinite ? min(max(primaryRatio, 0), 1) : 0.5
    // The minimum-only fit above guarantees both splits fit, regardless of requests.
    let widths = LayoutGeometry.anchoredSplit(
      origin: area.minX, length: area.width, usableLength: area.width,
      minimums: [primaryMin.width, columnMinWidth], weights: [ratio, 1 - ratio], gap: gap,
      fractions: [input.anchors[primary]?.width, input.anchor(for: column)?.width])!
    let right = input.preferences.stackPrimaryRight
    let primaryX = right ? area.maxX - widths[0].length : area.minX
    let columnX = right ? area.minX : widths[1].origin
    let primaryFrame = CGRect(
      x: primaryX, y: area.minY, width: widths[0].length, height: area.height)
    result.tiles = [WindowFrame(primary, primaryFrame)]
    result.anchorOutcomes[primary] = input.anchors[primary]?.outcome(
      in: area.size, frame: primaryFrame, width: widths[0], height: nil)
    let heights = LayoutGeometry.anchoredSplit(
      origin: area.minY, length: area.height, usableLength: area.height,
      minimums: column.map { input.minimum(of: $0).height }, gap: gap,
      fractions: column.map { input.anchors[$0]?.height }, suspended: column.count == 1)!
    for (window, h) in zip(column, heights) {
      let frame = CGRect(x: columnX, y: h.origin, width: widths[1].length, height: h.length)
      result.tiles.append(WindowFrame(window, frame))
      result.anchorOutcomes[window] = input.anchors[window]?.outcome(
        in: area.size, frame: frame, width: widths[1], height: h)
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

/// Tiles in a near-even grid, filled row by row in Space order. A partial last row
/// shares the full width by default, or lines up with the columns when minimums allow.
public enum GridLayout {
  public struct Shape: Equatable, Sendable {
    public let columns: Int
    public let rows: Int
    /// Tiles on screen; the remaining tiled windows overflow.
    public let count: Int

    public init(columns: Int, rows: Int, count: Int) {
      (self.columns, self.rows, self.count) = (columns, rows, count)
    }

    /// Tiles in the last row; fewer than `columns` when it is partial.
    public var lastRow: Int { count - (rows - 1) * columns }
  }

  /// Divider positions as relative column widths and row heights. Each applies while the
  /// grid has that many columns or rows; otherwise sizes are even.
  public struct Sizing: Equatable, Sendable {
    public var columns: [CGFloat]
    public var rows: [CGFloat]

    public init(columns: [CGFloat] = [], rows: [CGFloat] = []) {
      (self.columns, self.rows) = (columns, rows)
    }
  }

  public enum Axis: Sendable { case columns, rows }

  public static func arrange(_ input: LayoutInput, sizing: Sizing = Sizing()) -> Arrangement {
    let (start, gap) = LayoutGeometry.arrangement(floating: input)
    var result = start
    let tiled = input.tiled
    let grid = Grid(input, tiled: tiled, area: result.workArea, gap: gap, sizing: sizing)
    for i in 0..<grid.shape.count {
      let (row, column) = (i / grid.shape.columns, i % grid.shape.columns)
      let widths = row == grid.shape.rows - 1 ? grid.last : grid.columns
      let window = tiled[i]
      result.place(
        window, width: widths[column], height: grid.rows[row], anchor: input.anchors[window])
    }
    result.overflow = Array(tiled.dropFirst(grid.shape.count))
    return result
  }

  public static func shape(_ input: LayoutInput) -> Shape {
    let (area, gap) = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    return Grid.shape(
      input.tiled.map(input.minimum(of:)), area: area, gap: gap,
      columns: input.preferences.gridColumns)
  }

  /// Moves the divider after column or row `divider` by `delta` points (right or down),
  /// keeping both neighbours at or above their minimums. Returns the sizing to arrange with.
  public static func resize(
    _ sizing: Sizing, _ input: LayoutInput, _ axis: Axis, divider: Int, by delta: CGFloat
  ) -> Sizing {
    let (area, gap) = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    let grid = Grid(input, tiled: input.tiled, area: area, gap: gap, sizing: sizing)
    var lengths = (axis == .columns ? grid.columns : grid.rows).map(\.length)
    let mins = axis == .columns ? grid.columnMinimums : grid.rowMinimums
    guard divider >= 0, divider + 1 < lengths.count, delta.isFinite else { return sizing }
    let lower = min(0, mins[divider] - lengths[divider])
    let upper = max(0, lengths[divider + 1] - mins[divider + 1])
    let d = min(max(delta.rounded(), lower), upper)
    lengths[divider] += d
    lengths[divider + 1] -= d
    var result = sizing
    if axis == .columns { result.columns = lengths } else { result.rows = lengths }
    return result
  }

  /// The shared rows and columns, and the widths used by the final row.
  struct Grid {
    let shape: Shape
    let columns, rows, last: [LayoutGeometry.AnchorSpan]
    let columnMinimums, rowMinimums: [CGFloat]

    init(
      _ input: LayoutInput, tiled: [WindowID], area: CGRect, gap: CGFloat, sizing: Sizing
    ) {
      let minimums = tiled.map(input.minimum(of:))
      let preferences = input.preferences
      let shape = Grid.shape(minimums, area: area, gap: gap, columns: preferences.gridColumns)
      let (fullMinimums, rowMinimums, lastMinimums) = Grid.minimums(shape, minimums)
      var columnMinimums = fullMinimums
      var aligned = shape.lastRow == shape.columns
      if !aligned && !preferences.gridStretchLastRow {
        for (i, width) in lastMinimums.enumerated() {
          columnMinimums[i] = max(columnMinimums[i], width)
        }
        aligned =
          LayoutGeometry.fitCount(area.width, minimums: columnMinimums, gap: gap) == shape.columns
        if !aligned { columnMinimums = fullMinimums }
      }
      // A stretched row has its own dividers and contributes no requests to the columns.
      let lastStart = shape.count - shape.lastRow
      let sharedEnd = aligned ? shape.count : lastStart
      let widths = columnMinimums.indices.map { c in
        let indices = stride(from: c, to: sharedEnd, by: shape.columns)
        return input.anchor(for: indices.lazy.map { tiled[$0] })?.width
      }
      let heights = rowMinimums.indices.map { r in
        let start = r * shape.columns
        return input.anchor(for: tiled[start..<min(start + shape.columns, shape.count)])?.height
      }
      columns = LayoutGeometry.fittedSplit(
        origin: area.minX, length: area.width, minimums: columnMinimums,
        weights: sizing.columns.count == shape.columns ? sizing.columns : nil, gap: gap,
        fractions: widths)
      rows = LayoutGeometry.fittedSplit(
        origin: area.minY, length: area.height, minimums: rowMinimums,
        weights: sizing.rows.count == shape.rows ? sizing.rows : nil, gap: gap, fractions: heights)
      last =
        aligned
        ? columns
        : LayoutGeometry.fittedSplit(
          origin: area.minX, length: area.width, minimums: lastMinimums, gap: gap,
          fractions: tiled[lastStart..<shape.count].map { input.anchors[$0]?.width })
      self.shape = shape
      (self.columnMinimums, self.rowMinimums) = (columnMinimums, rowMinimums)
    }

    /// Minimum widths of the columns (over full rows) and of the last row's tiles, and
    /// minimum heights of the rows.
    static func minimums(_ shape: Shape, _ minimums: [CGSize]) -> (
      columns: [CGFloat], rows: [CGFloat], last: [CGFloat]
    ) {
      guard shape.count > 0 else { return ([], [], []) }
      let n = shape.columns
      let full = shape.lastRow == n ? shape.rows : shape.rows - 1
      let columns = (0..<n).map { c in (0..<full).map { minimums[$0 * n + c].width }.max() ?? 0 }
      let rows = (0..<shape.rows).map { r in
        minimums[(r * n)..<min(shape.count, (r + 1) * n)].map(\.height).max() ?? 0
      }
      let last = minimums[((shape.rows - 1) * n)..<shape.count].map(\.width)
      return (columns, rows, last)
    }

    /// The longest prefix of `minimums` that fits some grid, in its best shape: with a
    /// `preferred` column count, the fewest columns away from it; then cells closest to
    /// square, then fewest empty cells, then fewest columns. Preference never costs a tile.
    static func shape(_ minimums: [CGSize], area: CGRect, gap: CGFloat, columns preferred: Int = 0)
      -> Shape
    {
      // ponytail: O(n³) search, fine for a Space's window count.
      for count in stride(from: minimums.count, through: 1, by: -1) {
        var best: (shape: Shape, score: (Int, CGFloat))?
        for columns in 1...count {
          let rows = (count + columns - 1) / columns
          let shape = Shape(columns: columns, rows: rows, count: count)
          let (cols, rowMins, last) = Grid.minimums(shape, Array(minimums[..<count]))
          guard
            count == 1
              || (LayoutGeometry.fitCount(area.width, minimums: cols, gap: gap) == columns
                && LayoutGeometry.fitCount(area.width, minimums: last, gap: gap) == last.count
                && LayoutGeometry.fitCount(area.height, minimums: rowMins, gap: gap) == rows)
          else { continue }
          let aspect =
            (max(area.width, 1) / CGFloat(columns)) / (max(area.height, 1) / CGFloat(rows))
          let distance = preferred > 0 ? abs(columns - preferred) : 0
          let score = (
            distance, abs(log(aspect)) + CGFloat(rows * columns - count) / CGFloat(count)
          )
          if best == nil || score < best!.score { best = (shape, score) }
        }
        if let best { return best.shape }
      }
      return Shape(columns: 0, rows: 0, count: 0)
    }
  }
}
