import CoreGraphics

extension SpaceLayoutState {
  /// The same layout for a hidden Space and a proposed drop, without consuming live state.
  public func preview(of space: Space, input: LayoutInput) -> [WindowFrame] {
    var state = self
    var input = input
    input.floating = space.floating
    state.windowsChanged(input)
    state.focusChanged(to: space.lastFocus)
    state.restoreFrames(in: &input, members: space.windows)
    let arrangement = state.arrange(input, focus: space.lastFocus, recency: space.recency)
    return SpaceSummary.preview(arrangement, focus: space.lastFocus)
  }
}

/// A cross-Space drag snapshot. Hit-test the original miniature even while drawing a projection.
public struct SpaceMiniature: Sendable {
  public enum Target: Equatable, Sendable {
    case before(WindowID)
    case after(WindowID)
    case exchange(WindowID)
    case append
  }

  public struct Projection: Equatable, Sendable {
    public let source, destination: Space
    /// Destination frames in the same normalized, back-to-front order as `SpaceSummary.preview`.
    public let preview: [WindowFrame]
  }

  public let preview: [WindowFrame]
  private let model: SpaceModel
  private let window: WindowID
  private let source, destination: Space
  private let state: SpaceLayoutState
  private let input: LayoutInput
  private let eligible: Set<WindowID>

  /// Supply the destination's effective layout and display input. `windows` may omit absent
  /// members but must include eligible overflow windows, in Space order. Frame and minimum
  /// dictionaries can include the incoming window. The model owns floating status.
  public init?(
    model: SpaceModel, dragging window: WindowID, to id: SpaceID, state: SpaceLayoutState,
    input: LayoutInput
  ) {
    guard let source = model.spaceID(containing: window).flatMap(model.space), source.id != id,
      let destination = model.space(id), !input.bounds.isEmpty, !input.bounds.isInfinite
    else { return nil }
    let eligible = Set(input.windows)
    guard destination.windows.lazy.filter(eligible.contains).elementsEqual(input.windows) else {
      return nil
    }
    self.model = model
    self.window = window
    self.source = source
    self.destination = destination
    self.state = state
    self.input = input
    self.eligible = eligible
    preview = state.preview(of: destination, input: input)
  }

  private var appendOnly: Bool { state.layout == .floating || source.floating.contains(window) }

  /// `bounds` and `point` share a top-left origin. The middle half exchanges; the nearest
  /// edge offers insertion even when the layout has a single tile or no gap.
  public func target(at point: CGPoint, in bounds: CGRect) -> Target? {
    guard !bounds.isInfinite, bounds.contains(point) else { return nil }
    if appendOnly { return .append }
    let p = CGPoint(
      x: (point.x - bounds.minX) / bounds.width, y: (point.y - bounds.minY) / bounds.height)
    if let hit = preview.last(where: { $0.frame.contains(p) }) {
      guard !destination.floating.contains(hit.window) else { return .append }
      let x = (p.x - hit.frame.minX) / hit.frame.width
      let y = (p.y - hit.frame.minY) / hit.frame.height
      let along = abs(x - 0.5) >= abs(y - 0.5) ? x : y
      if along < 0.25 { return .before(hit.window) }
      if along >= 0.75 { return .after(hit.window) }
      return .exchange(hit.window)
    }

    // A gutter must have tiles on both sides. Empty cells and outer margins are background.
    let work = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap)
    guard work.gap > 0, !work.area.isEmpty else { return .append }
    // Offset whole-point edges before normalizing so the far end stays exclusive.
    func near(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat, length: CGFloat) -> Bool {
      let start = ((low * length).rounded() - work.gap) / length
      let end = ((high * length).rounded() + work.gap) / length
      return start <= value && value < end
    }

    // At a junction, accept facing edges but never a diagonal pair across an empty cell.
    func between(_ a: CGRect, _ b: CGRect) -> Bool {
      let left = min(a.maxX, b.maxX)
      let right = max(a.minX, b.minX)
      let top = min(a.maxY, b.maxY)
      let bottom = max(a.minY, b.minY)
      return (left <= p.x && p.x < right && top > bottom)
        || (top <= p.y && p.y < bottom && left > right)
    }

    var neighbor: WindowFrame?
    for tile in preview where !destination.floating.contains(tile.window) {
      guard near(p.x, tile.frame.minX, tile.frame.maxX, length: work.area.width),
        near(p.y, tile.frame.minY, tile.frame.maxY, length: work.area.height)
      else { continue }
      // Visual order can differ from Space order (right-hand primary, raised column).
      if let neighbor, between(neighbor.frame, tile.frame),
        let earlier = input.windows.first(where: { $0 == neighbor.window || $0 == tile.window })
      {
        return .after(earlier)
      }
      neighbor = tile
    }
    return .append
  }

  /// Resolve anchors in full membership, never in the clipped or z-ordered frame list.
  public func project(_ target: Target) -> Projection? {
    var proposed = model
    let position: Int
    switch target {
    case .append:
      position = destination.windows.count
    case .before(let anchor), .after(let anchor), .exchange(let anchor):
      guard !appendOnly, !destination.floating.contains(anchor),
        preview.contains(where: { $0.window == anchor }),
        let index = destination.windows.firstIndex(of: anchor)
      else { return nil }
      position = target == .after(anchor) ? index + 1 : index
      if case .exchange = target {
        guard let slot = source.windows.firstIndex(of: window),
          proposed.move(anchor, to: source.id, at: slot)
        else { return nil }
      }
    }
    guard proposed.move(window, to: destination.id, at: position),
      let from = proposed.space(source.id), let to = proposed.space(destination.id)
    else { return nil }
    var input = input
    input.windows = to.windows.filter { $0 == window || eligible.contains($0) }
    return Projection(source: from, destination: to, preview: state.preview(of: to, input: input))
  }
}
