import CoreGraphics

/// Resizable tracks over the Space order. A track is a run of consecutive tiled windows:
/// with `.columns` orientation tracks sit side by side and their windows stack inside them,
/// with `.rows` tracks stack and their windows sit side by side. Tracks are boundaries in
/// the Space order, never Spaces of their own and never a list of members: swapping two
/// windows across a boundary exchanges their places and leaves the boundary where it was.
/// Each window starts in its own track by default. Tracks that cannot fit overflow, as do
/// windows that cannot fit inside their track.
public enum TrackLayout {
  public typealias Axis = GridLayout.Axis

  public enum Direction: Sendable { case previous, next }

  public struct Track: Equatable, Sendable {
    /// Relative length along the orientation.
    public fileprivate(set) var width: CGFloat
    /// Each slot's relative length across the orientation, one per window, in order.
    public fileprivate(set) var shares: [CGFloat]
    /// Shaped by the user (group, split, resize); automatic grouping leaves it alone.
    fileprivate var manual = false
  }

  /// Track boundaries and sizes, by position in the tiled order.
  public struct Sizing: Equatable, Sendable {
    public var orientation: Axis
    public fileprivate(set) var tracks: [Track] = []
    /// The tiled order `tracks` describes. Only used to notice which positions left and
    /// which windows are new; the current order always decides who sits where.
    fileprivate var seen: [WindowID] = []
    /// The automatic group size the tracks were last matched with.
    fileprivate var groupSize = 1

    public init(orientation: Axis = .columns) { self.orientation = orientation }

    /// The same boundaries for the tiled order `tiled`. Positions of windows that left
    /// (closed, moved away, floated) are dropped, and a track whose last window left
    /// disappears. A new window inside a manual track joins it.
    public func matched(to tiled: [WindowID]) -> Sizing { matched(to: tiled, groupSize: groupSize) }

    /// As `matched(to:)`, and runs of tracks the user has not shaped are regrouped into
    /// tracks of `groupSize` consecutive windows (1...6). Shaped tracks keep their windows.
    public func matched(to tiled: [WindowID], groupSize: Int) -> Sizing {
      let range = LayoutPreferences.trackGroupSizeRange
      let size = min(max(groupSize, range.lowerBound), range.upperBound)
      guard tiled != seen || size != self.groupSize else { return self }
      let present = Set(tiled)
      let old = Set(seen)
      var kept: [Track] = []
      var position = 0
      for track in tracks {
        var survivor = Track(width: track.width, shares: [], manual: track.manual)
        for share in track.shares {
          if present.contains(seen[position]) { survivor.shares.append(share) }
          position += 1
        }
        if !survivor.shares.isEmpty { kept.append(survivor) }
      }
      var result = Sizing(orientation: orientation)
      result.seen = tiled
      result.groupSize = size
      let width = mean(kept.map(\.width))
      var (t, k) = (0, 0)
      for window in tiled {
        let existing = old.contains(window)
        if (existing || k > 0) && kept[t].manual {
          if k == 0 { result.tracks.append(Track(width: kept[t].width, shares: [], manual: true)) }
          let share = existing ? kept[t].shares[k] : mean(kept[t].shares)
          result.tracks[result.tracks.count - 1].shares.append(share)
        } else if let last = result.tracks.last, !last.manual, last.shares.count < size {
          result.tracks[result.tracks.count - 1].shares.append(1)
        } else {
          result.tracks.append(Track(width: existing ? kept[t].width : width, shares: [1]))
        }
        if existing {
          k += 1
          if k == kept[t].shares.count { (t, k) = (t + 1, 0) }
        }
      }
      return result
    }

    mutating func forget(_ window: WindowID) {
      guard seen.contains(window) else { return }
      self = matched(to: seen.filter { $0 != window })
    }

    /// Keep the slot instead of treating an exchange as a close followed by an insertion.
    mutating func replace(_ old: WindowID, with window: WindowID) {
      if let i = seen.firstIndex(of: old) { seen[i] = window }
    }

    /// The windows of each track, for the tiled order `tiled`.
    public func groups(_ tiled: [WindowID]) -> [[WindowID]] {
      var rest = tiled[...]
      return matched(to: tiled).tracks.map { track in
        defer { rest = rest.dropFirst(track.shares.count) }
        return Array(rest.prefix(track.shares.count))
      }
    }
  }

  /// A Track operation's result: the sizing to arrange with and, when the window has to
  /// move, its new position in the full slot order.
  public struct Change: Equatable, Sendable {
    public let sizing: Sizing
    public let position: Int?
  }

  public static func arrange(_ input: LayoutInput, sizing: Sizing = Sizing()) -> Arrangement {
    let (start, gap) = LayoutGeometry.arrangement(floating: input)
    var result = start
    let plan = Plan(input, area: result.workArea, gap: gap, sizing: sizing)
    let columns = plan.sizing.orientation == .columns
    for lane in plan.lanes {
      for (slot, cross) in zip(lane.items, lane.cross) {
        let window = slot.window
        result.place(
          window, width: columns ? lane.main : cross, height: columns ? cross : lane.main,
          anchor: input.anchors[window])
      }
    }
    let placed = Set(result.tiles.map(\.window))
    result.overflow = input.tiled.filter { !placed.contains($0) }
    return result
  }

  /// Moves `window` into the neighbouring track: to the end of the previous one or the
  /// start of the next. A track left empty disappears. Unchanged at the outer tracks.
  public static func group(
    _ sizing: Sizing, _ input: LayoutInput, window: WindowID, toward direction: Direction
  ) -> Change {
    let tiled = input.sizingTiles
    var result = sizing.matched(to: tiled, groupSize: input.preferences.trackGroupSize)
    let groups = result.groups(tiled)
    guard let t = groups.firstIndex(where: { $0.contains(window) }) else {
      return Change(sizing: result, position: nil)
    }
    let target = direction == .previous ? t - 1 : t + 1
    guard groups.indices.contains(target) else { return Change(sizing: result, position: nil) }
    let k = groups[t].firstIndex(of: window)!
    let share = mean(result.tracks[target].shares)
    result.tracks[target].manual = true
    result.tracks[t].manual = true
    if direction == .previous {
      result.tracks[target].shares.append(share)
    } else {
      result.tracks[target].shares.insert(share, at: 0)
    }
    result.tracks[t].shares.remove(at: k)
    if result.tracks[t].shares.isEmpty { result.tracks.remove(at: t) }
    let position: Int?
    if direction == .previous {
      position =
        k == 0 ? nil : moving(window, beside: groups[target].last!, after: true, &result, input)
    } else {
      position =
        k == groups[t].count - 1
        ? nil : moving(window, beside: groups[target].first!, after: false, &result, input)
    }
    return Change(sizing: result, position: position)
  }

  /// Splits `window` out of its track into a track of its own: before the track when it is
  /// the track's first window, else after it. Unchanged when it is alone already.
  public static func split(_ sizing: Sizing, _ input: LayoutInput, window: WindowID) -> Change {
    let tiled = input.sizingTiles
    var result = sizing.matched(to: tiled, groupSize: input.preferences.trackGroupSize)
    let groups = result.groups(tiled)
    guard let t = groups.firstIndex(where: { $0.contains(window) }), groups[t].count > 1 else {
      return Change(sizing: result, position: nil)
    }
    let k = groups[t].firstIndex(of: window)!
    let alone = Track(width: mean(result.tracks.map(\.width)), shares: [1], manual: true)
    result.tracks[t].manual = true
    result.tracks[t].shares.remove(at: k)
    result.tracks.insert(alone, at: k == 0 ? t : t + 1)
    let position =
      k == 0 || k == groups[t].count - 1
      ? nil : moving(window, beside: groups[t].last!, after: true, &result, input)
    return Change(sizing: result, position: position)
  }

  /// Grows `window` by `delta` points (negative shrinks). Along the orientation this moves
  /// the boundary after its track, or before it for the last track; across it, the divider
  /// after the window inside its track, or before it for the track's last window. A drag's
  /// `edge` names the boundary instead, and an outer edge changes nothing. Both sides keep
  /// their minimums. Unchanged when the window is alone on that axis or overflowed.
  public static func resize(
    _ sizing: Sizing, _ input: LayoutInput, window: WindowID, axis: Axis, by delta: CGFloat,
    edge: ResizeEdge? = nil, resized: (_ before: CGFloat, _ fraction: CGFloat) -> Void = { _, _ in }
  ) -> Sizing {
    let (area, gap) = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    let plan = Plan(input, area: area, gap: gap, sizing: sizing)
    var result = plan.sizing
    guard delta.isFinite,
      let t = plan.lanes.firstIndex(where: { $0.items.contains { $0.window == window } })
    else { return result }
    let usable = axis == .columns ? area.width : area.height
    if axis == result.orientation {
      let lanes = plan.lanes
      guard
        let change = moved(
          lanes.map(\.main.length), lanes.map(\.minimum), t, delta, edge: edge,
          weights: lanes.map { result.tracks[$0.index].width })
      else { return result }
      resized(lanes[t].main.length, change.length / usable)
      for (lane, width) in zip(lanes, change.lengths) { result.tracks[lane.index].width = width }
      result.tracks[lanes[t].index].manual = true
      result.tracks[lanes[change.other].index].manual = true
    } else {
      let lane = plan.lanes[t]
      let index = lane.items.firstIndex { $0.window == window }!
      guard
        let change = moved(
          lane.cross.map(\.length), lane.crossMinimums, index, delta,
          edge: edge, weights: lane.items.map { result.tracks[lane.index].shares[$0.index] })
      else { return result }
      resized(lane.cross[index].length, change.length / usable)
      for (slot, share) in zip(lane.items, change.lengths) {
        result.tracks[lane.index].shares[slot.index] = share
      }
      result.tracks[lane.index].manual = true
    }
    return result
  }

  /// Moves the boundary on `edge` of item `i` (with no edge, the one after it, or before it
  /// for the last item) so `i` grows by `delta`, clamped to both sides' minimums. Returns
  /// the new lengths as weights on the scale of `weights` and the other item that changed.
  /// Nil when that boundary is an outer edge or nothing moves.
  private static func moved(
    _ lengths: [CGFloat], _ minimums: [CGFloat], _ i: Int, _ delta: CGFloat,
    edge: ResizeEdge?, weights: [CGFloat]
  ) -> (lengths: [CGFloat], other: Int, length: CGFloat)? {
    let following = edge.map { $0 == .trailing } ?? (i + 1 < lengths.count)
    let (a, b, d) = following ? (i, i + 1, delta) : (i - 1, i, -delta)
    guard a >= 0, b < lengths.count else { return nil }
    var lengths = lengths
    let lower = min(0, minimums[a] - lengths[a])
    let upper = max(0, lengths[b] - minimums[b])
    let move = min(max(d.rounded(), lower), upper)
    guard move != 0 else { return nil }
    lengths[a] += move
    lengths[b] -= move
    let scale = weights.reduce(0, +) / max(lengths.reduce(0, +), 1)
    return (lengths.map { $0 * scale }, following ? b : a, lengths[i])
  }

  /// Moves `window` beside `anchor` in Space order, records the new tiled order in `sizing`
  /// and returns the position in the full order, including temporarily absent windows.
  private static func moving(
    _ window: WindowID, beside anchor: WindowID, after: Bool, _ sizing: inout Sizing,
    _ input: LayoutInput
  ) -> Int {
    var order = input.sizingOrder ?? input.windows
    order.removeAll { $0 == window }
    let position = order.firstIndex(of: anchor)! + (after ? 1 : 0)
    order.insert(window, at: position)
    sizing.seen = order.filter { !input.floating.contains($0) }
    return position
  }

  /// One arrangement's geometry: every track on screen with its windows that fit.
  struct Plan {
    typealias Slot = (index: Int, window: WindowID)
    struct Lane {
      let index: Int
      let main: LayoutGeometry.AnchorSpan
      let minimum: CGFloat
      let items: ArraySlice<Slot>
      let cross: [LayoutGeometry.AnchorSpan]
      let crossMinimums: [CGFloat]
    }

    let sizing: Sizing
    var lanes: [Lane] = []

    init(_ input: LayoutInput, area: CGRect, gap: CGFloat, sizing: Sizing) {
      let tiled = input.sizingTiles
      self.sizing = sizing.matched(to: tiled, groupSize: input.preferences.trackGroupSize)
      let columns = sizing.orientation == .columns
      let along = { (s: CGSize) in columns ? s.width : s.height }
      let across = { (s: CGSize) in columns ? s.height : s.width }
      let (mainOrigin, mainLength) = columns ? (area.minX, area.width) : (area.minY, area.height)
      let (crossOrigin, crossLength) = columns ? (area.minY, area.height) : (area.minX, area.width)

      // Leave gaps out of the geometry, but resize the original tracks and slots.
      let eligible = input.sizingOrder == nil ? nil : Set(input.windows)
      let fitted = self.sizing.groups(tiled).enumerated().compactMap {
        index, group -> (index: Int, items: ArraySlice<Slot>)? in
        let slots = group.enumerated().compactMap { i, window -> Slot? in
          eligible?.contains(window) == false ? nil : (i, window)
        }
        guard !slots.isEmpty else { return nil }
        let minimums = slots.map { across(input.minimum(of: $0.window)) }
        let count = LayoutGeometry.fitCount(crossLength, minimums: minimums, gap: gap)
        return (index, slots.prefix(count))
      }
      let minimums = fitted.map { lane in
        lane.items.map { along(input.minimum(of: $0.window)) }.max() ?? 0
      }
      let count = LayoutGeometry.fitCount(mainLength, minimums: minimums, gap: gap)
      let mains = LayoutGeometry.fittedSplit(
        origin: mainOrigin, length: mainLength, minimums: Array(minimums[..<count]),
        weights: fitted[..<count].map { self.sizing.tracks[$0.index].width }, gap: gap,
        fractions: fitted[..<count].map {
          let anchor = input.anchor(for: $0.items.lazy.map(\.window))
          return columns ? anchor?.width : anchor?.height
        })
      for (t, main) in mains.enumerated() {
        let (index, items) = fitted[t]
        let crossMinimums = items.map { across(input.minimum(of: $0.window)) }
        let cross = LayoutGeometry.fittedSplit(
          origin: crossOrigin, length: crossLength, minimums: crossMinimums,
          weights: items.map { self.sizing.tracks[index].shares[$0.index] }, gap: gap,
          fractions: items.map {
            columns ? input.anchors[$0.window]?.height : input.anchors[$0.window]?.width
          })
        lanes.append(
          Lane(
            index: index, main: main, minimum: minimums[t], items: items, cross: cross,
            crossMinimums: crossMinimums))
      }
    }
  }
}

struct TrackMove: Equatable, Sendable {
  let tile: WindowID
  let after: WindowID?
}

extension LayoutInput {
  /// Stage the model move with the pass, even when the preceding slot isn't visible.
  @discardableResult
  package mutating func moveTrackTile(_ tile: WindowID, to position: Int) -> WindowID? {
    var order = sizingOrder ?? windows
    order.removeAll { $0 == tile }
    order.insert(tile, at: position)
    if sizingOrder != nil {
      let eligible = Set(windows)
      sizingOrder = order
      windows = order.filter(eligible.contains)
    } else {
      windows = order
    }
    let anchor = position == 0 ? nil : order[position - 1]
    trackMove = TrackMove(tile: tile, after: anchor)
    return anchor
  }
}

private func mean(_ values: [CGFloat]) -> CGFloat {
  values.isEmpty ? 1 : values.reduce(0, +) / CGFloat(values.count)
}
