import CoreGraphics

/// Recursive binary subdivision derived from Space order. Divider `i` splits the `i`-th
/// tiled pane off from every pane after it, so a new last window splits only the last pane
/// and a removed window's pane collapses into its neighbour. Dividers cross the work area's
/// longer side first (side by side in landscape, stacked in portrait), then alternate.
/// Windows that cannot fit beside the panes before them overflow, in Space order.
public enum BSPLayout {
  public typealias Axis = GridLayout.Axis

  /// Each divider's share for its first side, by divider position. Positions, not windows,
  /// own the ratios. Dividers without an override follow the default split.
  public struct Sizing: Equatable, Sendable {
    public var ratios: [CGFloat?]

    public init(ratios: [CGFloat?] = []) { self.ratios = ratios }

    func ratio(_ divider: Int, default fallback: CGFloat) -> CGFloat {
      guard divider < ratios.count, let ratio = ratios[divider], ratio.isFinite else {
        return fallback
      }
      return min(max(ratio, 0), 1)
    }
  }

  public static func arrange(_ input: LayoutInput, sizing: Sizing = Sizing()) -> Arrangement {
    let (start, gap) = LayoutGeometry.arrangement(floating: input)
    var result = start
    let tree = Tree(input, area: result.workArea, gap: gap, sizing: sizing)
    result.tiles = tree.tiles
    result.overflow = tree.overflow
    result.anchorOutcomes.merge(tree.outcomes) { _, tile in tile }
    return result
  }

  /// Grows `window` along `axis` by `delta` points (negative shrinks) by moving the divider
  /// that bounds it there: its own when that divider runs across `axis`, else the nearest
  /// one before it that does. A drag's `edge` names the divider instead (leading: the one
  /// before, trailing: its own), and then the next divider across `axis` keeps its place so
  /// the opposite edge stays put. Both sides keep their minimums. Returns the sizing to
  /// arrange with; unchanged when no divider applies.
  public static func resize(
    _ sizing: Sizing, _ input: LayoutInput, window: WindowID, axis: Axis, by delta: CGFloat,
    edge: ResizeEdge? = nil, resized: (_ before: CGFloat, _ fraction: CGFloat) -> Void = { _, _ in }
  ) -> Sizing {
    let (area, gap) = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    let tree = Tree(input, area: area, gap: gap, sizing: sizing)
    guard delta.isFinite, let j = tree.tiles.firstIndex(where: { $0.window == window })
    else { return sizing }
    let own = j < tree.nodes.count && tree.nodes[j].axis == axis ? j : nil
    let leading = edge.map { $0 == .leading } ?? (own == nil)
    guard let divider = leading ? (0..<j).last(where: { tree.nodes[$0].axis == axis }) : own
    else { return sizing }
    let move = leading ? -delta : delta
    let node = tree.nodes[divider]
    let total = node.length - gap
    let next =
      edge == nil
      ? nil : (divider + 1..<tree.nodes.count).first { tree.nodes[$0].axis == axis }
    let lower = min(node.firstMinimum, node.first)
    var upper = max(total - node.restMinimum, node.first)
    if let next {
      // Moving toward the held divider shrinks the pane before it, down to its minimum.
      let held = tree.nodes[next]
      upper = min(upper, node.first + max(held.first - held.firstMinimum, 0))
    }
    let first = min(max(node.first + move.rounded(), lower), upper)
    guard first != node.first, total > 0 else { return sizing }
    let frame = tree.tiles[j].frame
    let before = axis == .columns ? frame.width : frame.height
    let change = leading ? node.first - first : first - node.first
    resized(before, (before + change) / (axis == .columns ? area.width : area.height))
    var result = sizing
    while result.ratios.count <= (next ?? divider) { result.ratios.append(nil) }
    result.ratios[divider] = first / total
    if let next {
      let held = tree.nodes[next]
      let shift = first - node.first
      result.ratios[next] = (held.first - shift) / (held.length - shift - gap)
    }
    return result
  }

  /// One subdivision's geometry: a pane per fitting window and every divider's node.
  struct Tree {
    struct Node {
      let axis: Axis
      /// The node's length along `axis`, its first side's, and both sides' minimums.
      let length, first, firstMinimum, restMinimum: CGFloat
    }

    var tiles: [WindowFrame] = []
    var overflow: [WindowID] = []
    var outcomes: [WindowID: WindowAnchor.Outcome] = [:]
    var nodes: [Node] = []

    init(_ input: LayoutInput, area: CGRect, gap: CGFloat, sizing: Sizing) {
      let range = LayoutPreferences.bspRatioRange
      let percent = min(max(input.preferences.bspRatio, range.lowerBound), range.upperBound)
      let defaultRatio = CGFloat(percent) / 100
      let tiled = input.tiled
      let minimums = tiled.map(input.minimum(of:))
      guard !minimums.isEmpty else { return }
      let wide =
        switch input.preferences.bspFirstSplit {
        case .automatic: area.width >= area.height
        case .columns: true
        case .rows: false
        }
      let axis = { (i: Int) -> Axis in wide == i.isMultiple(of: 2) ? .columns : .rows }

      // The longest Space-order prefix whose subdivision fits, with each subtree's minimum.
      // ponytail: O(n²) prefix search, fine for a Space's window count.
      var count = minimums.count
      var subtree: [CGSize] = []
      while true {
        subtree = Array(minimums[..<count])
        for i in stride(from: count - 2, through: 0, by: -1) {
          let (m, rest) = (minimums[i], subtree[i + 1])
          subtree[i] =
            axis(i) == .columns
            ? CGSize(width: m.width + gap + rest.width, height: max(m.height, rest.height))
            : CGSize(width: max(m.width, rest.width), height: m.height + gap + rest.height)
        }
        if count == 1 || (subtree[0].width <= area.width && subtree[0].height <= area.height) {
          break
        }
        count -= 1
      }

      overflow = Array(tiled.dropFirst(count))
      var width: LayoutGeometry.AnchorSpan?
      var height: LayoutGeometry.AnchorSpan?
      func append(_ frame: CGRect) {
        let window = tiled[tiles.count]
        tiles.append(WindowFrame(window, frame))
        outcomes[window] = input.anchors[window]?.outcome(
          in: area.size, frame: frame, width: width, height: height)
      }
      var rect = area
      for i in 0..<count - 1 {
        let columns = axis(i) == .columns
        let along = { (s: CGSize) in columns ? s.width : s.height }
        let (origin, length) = columns ? (rect.minX, rect.width) : (rect.minY, rect.height)
        let ratio = sizing.ratio(i, default: defaultRatio)
        // Only panes before the next same-axis cut span the entire remaining side.
        let fraction = { (a: WindowAnchor?) in columns ? a?.width : a?.height }
        let end = i + 3 == count ? count : i + 2
        let restAnchor = input.anchor(for: tiled[(i + 1)..<end])
        let parts = LayoutGeometry.anchoredOrPlain(
          origin: origin, length: length, usableLength: along(area.size),
          minimums: [along(minimums[i]), along(subtree[i + 1])],
          weights: [ratio, 1 - ratio], gap: gap,
          fractions: [fraction(input.anchors[tiled[i]]), fraction(restAnchor)])
        let (first, rest) = (parts[0], parts[1])
        nodes.append(
          Node(
            axis: axis(i), length: length, first: first.length,
            firstMinimum: along(minimums[i]), restMinimum: along(subtree[i + 1])))
        if columns {
          width = first
          append(CGRect(x: first.origin, y: rect.minY, width: first.length, height: rect.height))
          width = rest
          rect = CGRect(x: rest.origin, y: rect.minY, width: rest.length, height: rect.height)
        } else {
          height = first
          append(CGRect(x: rect.minX, y: first.origin, width: rect.width, height: first.length))
          height = rest
          rect = CGRect(x: rect.minX, y: rest.origin, width: rect.width, height: rest.length)
        }
      }
      append(rect)
    }
  }
}
