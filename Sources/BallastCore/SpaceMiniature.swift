import CoreGraphics

extension SpaceLayoutState {
  /// The same layout for a hidden Space and a proposed drop, without consuming live state.
  public func preview(of space: Space, input: LayoutInput) -> [WindowFrame] {
    previewGeometry(of: space, input: input).normalized
  }

  fileprivate func previewGeometry(of space: Space, input: LayoutInput) -> SpacePreview {
    var state = self
    var input = input
    input.floating = space.floating
    let arrangement = state.arrange(input, in: space, focus: space.lastFocus)
    return SpacePreview(arrangement, focus: space.lastFocus)
  }
}

/// The exact drop offered during hover. Window names carry the tracked lifetimes, so even
/// a new window with the same process and number cannot inherit an old drop.
public struct SpaceDrop: Equatable, Sendable {
  let source, destination: Space
  let dragged: WindowName
  let anchor: WindowName?
  let target: SpaceMiniature.Target
  let layout: LayoutName
  let bounds: CGRect
  let frames: [WindowFrame]
  /// The normalized destination layout the drop promises, including the incoming window.
  package let projection: [WindowFrame]
  let eligible: [WindowID]

  public var from: SpaceID { source.id }
  public var to: SpaceID { destination.id }

  func matches(_ model: SpaceModel) -> Bool {
    model.space(from) == source && model.space(to) == destination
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

  public var preview: [WindowFrame] { geometry.normalized }
  private let geometry: SpacePreview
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
    guard let source = model.memberSpaceID(containing: window).flatMap(model.space),
      source.id != id, let destination = model.space(id), !input.bounds.isEmpty,
      !input.bounds.isInfinite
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
    geometry = state.previewGeometry(of: destination, input: input)
  }

  private var appendOnly: Bool { state.layout == .floating || source.floating.contains(window) }

  /// `bounds` and `point` share a top-left origin. The middle half exchanges; the nearest
  /// edge offers insertion even when the layout has a single tile or no gap.
  public func target(at point: CGPoint, in bounds: CGRect) -> Target? {
    guard !bounds.isInfinite, bounds.contains(point) else { return nil }
    if appendOnly { return .append }
    let area = geometry.area
    guard !area.isEmpty else { return .append }
    // Project each edge independently: normalized origin + width can overshoot an open end.
    func x(_ edge: CGFloat) -> CGFloat {
      bounds.minX + (edge - area.minX) * bounds.width / area.width
    }
    func y(_ edge: CGFloat) -> CGFloat {
      bounds.minY + (edge - area.minY) * bounds.height / area.height
    }
    func contains(_ frame: CGRect) -> Bool {
      x(frame.minX) <= point.x && point.x < x(frame.maxX)
        && y(frame.minY) <= point.y && point.y < y(frame.maxY)
    }
    if let hit = geometry.frames.last(where: { contains($0.frame) }) {
      guard !destination.floating.contains(hit.window) else { return .append }
      let left = x(hit.frame.minX)
      let top = y(hit.frame.minY)
      let horizontal = (point.x - left) / (x(hit.frame.maxX) - left)
      let vertical = (point.y - top) / (y(hit.frame.maxY) - top)
      let along = abs(horizontal - 0.5) >= abs(vertical - 0.5) ? horizontal : vertical
      if along < 0.25 { return .before(hit.window) }
      if along >= 0.75 { return .after(hit.window) }
      return .exchange(hit.window)
    }

    // A gutter must have tiles on both sides. Empty cells and outer margins are background.
    let gap = LayoutGeometry.workArea(
      bounds: input.bounds, reserved: input.reserved, gap: input.gap, outerGap: input.outerGap
    ).gap
    guard gap > 0 else { return .append }

    // At a junction, accept facing edges but never a diagonal pair across an empty cell.
    func between(_ a: CGRect, _ b: CGRect) -> Bool {
      let left = min(a.maxX, b.maxX)
      let right = max(a.minX, b.minX)
      let top = min(a.maxY, b.maxY)
      let bottom = max(a.minY, b.minY)
      return (x(left) <= point.x && point.x < x(right) && top > bottom)
        || (y(top) <= point.y && point.y < y(bottom) && left > right)
    }

    var neighbor: WindowFrame?
    for tile in geometry.frames where !destination.floating.contains(tile.window) {
      guard contains(tile.frame.insetBy(dx: -gap, dy: -gap)) else { continue }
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

  /// Capture the same target as the projection, using names from the drag snapshot.
  public func drop(_ target: Target, name: (WindowID) -> WindowName?) -> SpaceDrop? {
    guard let dragged = name(window), dragged.window == window, let projected = project(target)
    else { return nil }
    let anchor: WindowName?
    switch target {
    case .append: anchor = nil
    case .before(let id), .after(let id), .exchange(let id):
      guard let tracked = name(id), tracked.window == id else { return nil }
      anchor = tracked
    }
    return SpaceDrop(
      source: source, destination: destination, dragged: dragged, anchor: anchor, target: target,
      layout: state.layout, bounds: input.bounds, frames: geometry.frames,
      projection: projected.preview, eligible: input.windows)
  }

  /// Resolve insertion against the full run. Exchange only the visible member, placing
  /// its replacement before the survivors if it was first, otherwise after them.
  private func position(_ target: Target) -> Int? {
    switch target {
    case .append: return destination.windows.count
    case .before(let anchor), .after(let anchor), .exchange(let anchor):
      guard !appendOnly, !destination.floating.contains(anchor),
        geometry.frames.contains(where: { $0.window == anchor })
      else { return nil }
      let group = destination.stackGroup(containing: anchor)
      let head = group?.members.first ?? anchor
      guard let first = destination.windows.firstIndex(of: head) else { return nil }
      let end = first + (group?.members.count ?? 1)
      if target == .before(anchor) { return first }
      if target == .after(anchor) { return end }
      return anchor == head ? first : end - 1
    }
  }

  func proposed(_ target: Target) -> SpaceModel? {
    guard let position = position(target) else { return nil }
    var proposed = model
    var rank: Int?
    if case .exchange(let anchor) = target {
      rank = destination.recency.firstIndex(of: anchor)
      // The anchor lands where the dragged window sat, or after its surviving group.
      let group = source.stackGroup(containing: window)
      guard let index = source.windows.firstIndex(of: group?.members.last ?? window),
        proposed.transfer(
          anchor, to: source.id, at: group == nil ? index : index + 1,
          recency: source.recency.firstIndex(of: window))
      else { return nil }
    }
    guard proposed.transfer(window, to: destination.id, at: position, recency: rank) else {
      return nil
    }
    return proposed
  }

  public func project(_ target: Target) -> Projection? {
    guard let proposed = proposed(target),
      let from = proposed.space(source.id), let to = proposed.space(destination.id)
    else { return nil }
    var input = input
    input.windows = to.windows.filter { $0 == window || eligible.contains($0) }
    var state = state
    // A grouped anchor has no slot of its own: its sizing hint stays with the survivors.
    if case .exchange(let anchor) = target, destination.stackGroup(containing: anchor) == nil {
      state.exchange(anchor, for: window)
    }
    return Projection(source: from, destination: to, preview: state.preview(of: to, input: input))
  }
}
