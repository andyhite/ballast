import CoreGraphics

extension LayoutGeometry {
  /// One shared row, column or split span, not one entry per window in it.
  public struct AnchorSpan: Equatable, Sendable {
    public enum Constraint: Equatable, Sendable {
      case minimum, shortage, surplus, shared, suspended
    }

    public let origin: CGFloat
    public let length: CGFloat
    /// Full-precision points on the usable display axis, before fitting this split.
    public let requested: CGFloat?
    public let constraint: Constraint?
  }

  /// Grid and Track have already fitted the visible spans by minimum size. A lone
  /// span fills the axis without a divider, so its request is suspended.
  static func fittedSplit(
    origin: CGFloat, length: CGFloat, minimums: [CGFloat], weights: [CGFloat]? = nil,
    gap: CGFloat, fractions: [CGFloat?]
  ) -> [AnchorSpan] {
    anchoredOrPlain(
      origin: origin, length: length, usableLength: length, minimums: minimums,
      weights: weights, gap: gap, fractions: fractions, suspended: minimums.count == 1)
  }

  /// `anchoredSplit`, or an unanchored split when it refuses (overflow, mismatched or
  /// non-finite input). Never traps; mismatched weights are ignored.
  static func anchoredOrPlain(
    origin: CGFloat, length: CGFloat, usableLength: CGFloat, minimums: [CGFloat],
    weights: [CGFloat]? = nil, gap: CGFloat, fractions: [CGFloat?], suspended: Bool = false
  ) -> [AnchorSpan] {
    if let spans = anchoredSplit(
      origin: origin, length: length, usableLength: usableLength, minimums: minimums,
      weights: weights, gap: gap, fractions: fractions, suspended: suspended)
    {
      return spans
    }
    let clean = { (v: CGFloat) in v.isFinite ? max(v, 0) : 0 }
    let w = weights?.count == minimums.count ? weights?.map { $0.isFinite ? $0 : 1 } : nil
    return split(
      origin: origin.isFinite ? origin : 0, length: clean(length), minimums: minimums.map(clean),
      weights: w, gap: clean(gap)
    ).map { AnchorSpan(origin: $0.origin, length: $0.length, requested: nil, constraint: nil) }
  }

  /// `length` includes internal gaps; `usableLength` is the whole work area on this axis.
  /// Supply whole-point geometry and one fraction (nil for flexible) per span in layout order.
  /// On nil, apply the layout's normal overflow policy and retry with its visible spans.
  public static func anchoredSplit(
    origin: CGFloat, length: CGFloat, usableLength: CGFloat, minimums: [CGFloat],
    weights: [CGFloat]? = nil, gap: CGFloat, fractions: [CGFloat?], suspended: Bool = false
  ) -> [AnchorSpan]? {
    guard fractions.count == minimums.count, weights == nil || weights?.count == minimums.count,
      length.isFinite, usableLength.isFinite, gap.isFinite, origin.isFinite,
      minimums.allSatisfy(\.isFinite), weights?.allSatisfy(\.isFinite) ?? true,
      fractions.allSatisfy({ $0?.isFinite ?? true }),
      fitCount(length, minimums: minimums, gap: gap) == minimums.count
    else { return nil }

    if suspended || !fractions.contains(where: { $0 != nil }) {
      let parts = split(
        origin: origin, length: length, minimums: minimums, weights: weights, gap: gap)
      return parts.enumerated().map { i, part in
        AnchorSpan(
          origin: part.origin, length: part.length,
          requested: fractions[i].map { $0 * usableLength },
          constraint: fractions[i] == nil ? nil : .suspended)
      }
    }

    let requests = fractions.map { $0.map { $0 * usableLength } }
    let anchored = requests.indices.filter { requests[$0] != nil }
    let total = length - gap * CGFloat(minimums.count - 1)
    let flexible = requests.indices.filter { requests[$0] == nil }
    let budget = total - flexible.reduce(0) { $0 + minimums[$1] }
    var sizes = minimums
    for i in anchored { sizes[i] = max(minimums[i], requests[i]!) }
    let balance = budget - anchored.reduce(0) { $0 + sizes[$1] }
    if balance < 0 || flexible.isEmpty {
      adjustAnchors(anchored, sizes: &sizes, minimums: minimums, balance: balance)
    }

    // Round only the running headroom. Integral minimums never lose a point to rounding.
    var running: CGFloat = 0
    var used: CGFloat = 0
    for i in anchored {
      let start = running.rounded()
      running += sizes[i] - minimums[i]
      sizes[i] = minimums[i] + running.rounded() - start
      used += sizes[i]
    }
    if flexible.isEmpty {
      // As in fitCount, a lone tile fills even an area smaller than its minimum.
      sizes[sizes.count - 1] += total - used
    } else {
      let parts = split(
        origin: 0, length: total - used, minimums: flexible.map { minimums[$0] },
        weights: weights.map { weights in flexible.map { weights[$0] } }, gap: 0)
      for (i, part) in zip(flexible, parts) { sizes[i] = part.length }
    }

    var position = origin
    return sizes.indices.map { i in
      defer { position += sizes[i] + gap }
      return AnchorSpan(
        origin: position, length: sizes[i], requested: requests[i], minimum: minimums[i])
    }
  }

  /// Freeze the shortest headroom first so each remaining anchor pays the same point cost.
  private static func adjustAnchors(
    _ indices: [Int], sizes: inout [CGFloat], minimums: [CGFloat], balance: CGFloat
  ) {
    var remaining = balance
    var order = indices
    if balance < 0 {
      order.sort { sizes[$0] - minimums[$0] < sizes[$1] - minimums[$1] }
    }
    for (offset, i) in order.enumerated() {
      let change = max(minimums[i] - sizes[i], remaining / CGFloat(order.count - offset))
      sizes[i] += change
      remaining -= change
    }
  }
}

extension Arrangement {
  mutating func place(
    _ window: WindowID, width: LayoutGeometry.AnchorSpan, height: LayoutGeometry.AnchorSpan,
    anchor: WindowAnchor?
  ) {
    let frame = CGRect(
      x: width.origin, y: height.origin, width: width.length, height: height.length)
    tiles.append(WindowFrame(window, frame))
    if let anchor {
      anchorOutcomes[window] = anchor.outcome(
        in: workArea.size, frame: frame, width: width, height: height)
    }
  }
}

extension LayoutGeometry.AnchorSpan {
  init(origin: CGFloat, length: CGFloat, requested: CGFloat?, minimum: CGFloat) {
    let constraint: Constraint?
    // Rounding adjacent boundaries can put a fractional target on either whole point.
    if let requested, abs(length - requested) >= 1 {
      if length < requested {
        constraint = .shortage
      } else {
        constraint = requested < minimum ? .minimum : .surplus
      }
    } else {
      constraint = nil
    }
    self.init(origin: origin, length: length, requested: requested, constraint: constraint)
  }
}
