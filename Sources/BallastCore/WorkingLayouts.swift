/// Temporary layout choices (shortcut changes) kept apart from the saved configuration.
///
/// A choice belongs to one Space for the current setup session. Switching Spaces keeps it;
/// a different setup discards every choice. Resizing, maximizing or a display geometry change
/// never changes the `DisplaySetup`, so none of them ends the session. This type lives in
/// memory only, so relaunching drops it, and the only way into a `Configuration` is `save`.
public struct WorkingLayouts: Equatable, Sendable {
  private var overrides: [SpaceID: LayoutName] = [:]
  /// The layout each Space showed before Monocle, so toggling Monocle returns there.
  private var monocleFrom: [SpaceID: LayoutName] = [:]
  private var session: DisplaySetup?

  public init() {}

  /// Call with the current setup whenever displays are re-read. A different setup than the
  /// one this session started with discards every temporary layout; the same one keeps them.
  public mutating func sync(setup: DisplaySetup) {
    if let session, session != setup { restore() }
    session = setup
  }

  /// Restore the saved layouts without ending this setup's session.
  package mutating func restore() {
    overrides = [:]
    monocleFrom = [:]
  }

  /// Settings replaces temporary choices only where the live saved layout changed.
  /// A held shortcut save may have been overtaken by a newer temporary choice.
  public mutating func reconcile(
    from previous: Configuration, to next: Configuration, saving save: LayoutSave? = nil
  ) {
    guard let session, !overrides.isEmpty || !monocleFrom.isEmpty else { return }
    let before = previous.resolution(for: session).spaces
    let after = next.resolution(for: session).spaces
    for (space, layout) in overrides {
      let saved = after[space]?.layout
      let committing = save?.setup == session && save?.space == space
      if saved == nil || saved == layout || (!committing && before[space]?.layout != saved) {
        overrides[space] = nil
      }
    }
    for space in monocleFrom.keys where after[space] == nil {
      monocleFrom[space] = nil
    }
  }

  /// The layout to apply to `space`: its temporary one, else the saved one in `resolved`.
  public func layout(of space: SpaceID, resolved: ResolvedSpace) -> LayoutName {
    overrides[space] ?? resolved.layout
  }

  /// Sets a temporary layout. Choosing the saved layout again leaves nothing unsaved.
  /// Choosing Monocle remembers the layout it replaced; any other choice forgets it.
  public mutating func set(_ layout: LayoutName, for space: SpaceID, resolved: ResolvedSpace) {
    let current = self.layout(of: space, resolved: resolved)
    if layout != .monocle {
      monocleFrom[space] = nil
    } else if current != .monocle {
      monocleFrom[space] = current
    }
    overrides[space] = layout == resolved.layout ? nil : layout
  }

  /// Enters Monocle, or leaves it for the layout it was entered from (Stack when the setup
  /// saved Monocle). Saves nothing.
  public mutating func toggleMonocle(_ space: SpaceID, resolved: ResolvedSpace) {
    let monocle = layout(of: space, resolved: resolved) == .monocle
    set(monocle ? monocleFrom[space] ?? .stack : .monocle, for: space, resolved: resolved)
  }

  /// A direct choice outside the cycle starts at the first favorite on the next press.
  public mutating func cycle(
    _ space: SpaceID, resolved: ResolvedSpace, among order: [LayoutName] = LayoutName.all
  ) {
    guard !order.isEmpty else { return }
    let current = layout(of: space, resolved: resolved)
    let next = order.firstIndex(of: current).map { ($0 + 1) % order.count } ?? 0
    set(order[next], for: space, resolved: resolved)
  }

  /// True when `space` shows a layout that differs from the saved one.
  public func hasUnsavedChanges(of space: SpaceID, resolved: ResolvedSpace) -> Bool {
    overrides[space].map { $0 != resolved.layout } ?? false
  }

  /// What "Save to This Setup" would do for `space`, decided before anything is written.
  public enum SaveCheck: Equatable, Sendable {
    /// The temporary layout can be saved.
    case ready
    /// The Space shows its saved layout, or the session belongs to another setup.
    case nothingUnsaved
    /// The Space has no usable saved display in this setup (unmapped, or its display is
    /// missing). A fallback placement is never saved; the user assigns a display first.
    case needsAssignment
  }

  public func saveCheck(_ space: SpaceID, resolution: SpaceResolution, setup: DisplaySetup)
    -> SaveCheck
  {
    guard setup == session, let layout = overrides[space], let resolved = resolution.spaces[space],
      layout != resolved.layout
    else { return .nothingUnsaved }
    return resolved.isFallback ? .needsAssignment : .ready
  }

  /// "Save to This Setup" as an edit that replays the same way on any configuration: it sets
  /// only the layout, for one Space in one setup.
  public struct LayoutSave: Equatable, Sendable {
    public let space: SpaceID
    public let setup: DisplaySetup
    public let layout: LayoutName

    /// Writes the layout over the Space's assignment as `configuration` resolves it, keeping
    /// its display and touching no other Space or setup. A setup that was never saved gets its
    /// current resolved placement for every Space first, so the rest do not move. Refuses a
    /// Space the configuration no longer lists or one that has no saved display there.
    public func apply(to configuration: inout Configuration) throws(Configuration.AssignmentError) {
      try configuration.assign(\.layout, layout, to: space, in: setup)
    }
  }

  /// The save "Save to This Setup" would make for `space`; nil unless `saveCheck` is `.ready`.
  /// Holds no reference to this value, so a held save replays unchanged.
  public func layoutSave(_ space: SpaceID, resolution: SpaceResolution, setup: DisplaySetup)
    -> LayoutSave?
  {
    guard saveCheck(space, resolution: resolution, setup: setup) == .ready,
      let layout = overrides[space]
    else { return nil }
    return LayoutSave(space: space, setup: setup, layout: layout)
  }

  /// Call once `save` is written: forgets the Space's temporary layout if it is still the one
  /// saved in this session's setup. A later choice, or another Space's, stays.
  public mutating func committed(_ save: LayoutSave) {
    guard session == save.setup, overrides[save.space] == save.layout else { return }
    overrides[save.space] = nil
  }

  /// "Save to This Setup" in one step: `layoutSave`, applied to `configuration`, then
  /// `committed`. Returns false, changing nothing, unless `saveCheck` is `.ready`.
  @discardableResult
  public mutating func save(
    _ space: SpaceID, resolution: SpaceResolution, setup: DisplaySetup,
    into configuration: inout Configuration
  ) -> Bool {
    guard let save = layoutSave(space, resolution: resolution, setup: setup),
      (try? save.apply(to: &configuration)) != nil
    else { return false }
    committed(save)
    return true
  }
}
