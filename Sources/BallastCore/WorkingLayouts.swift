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
    if let session, session != setup {
      overrides = [:]
      monocleFrom = [:]
    }
    session = setup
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

  /// Shows the layout after the current one in `LayoutName.all`, wrapping. Saves nothing.
  public mutating func cycle(_ space: SpaceID, resolved: ResolvedSpace) {
    let all = LayoutName.all
    let i = all.firstIndex(of: layout(of: space, resolved: resolved)) ?? -1
    set(all[(i + 1) % all.count], for: space, resolved: resolved)
  }

  /// True when `space` shows a layout that differs from the saved one.
  public func hasUnsavedChanges(of space: SpaceID, resolved: ResolvedSpace) -> Bool {
    overrides[space].map { $0 != resolved.layout } ?? false
  }

  /// "Save to This Setup": writes `space`'s temporary layout into the saved mapping for the
  /// current setup, touching no other Space and no other setup. A setup that was never saved
  /// gets its current resolved placement for every Space first, so saving one layout does not
  /// move the rest. Returns false when there was nothing unsaved to save, or when the Space's
  /// placement is a fallback (its saved display is missing), which must never be saved.
  @discardableResult
  public mutating func save(
    _ space: SpaceID, resolution: SpaceResolution, setup: DisplaySetup,
    into configuration: inout Configuration
  ) -> Bool {
    guard setup == session, let layout = overrides[space], let resolved = resolution.spaces[space],
      layout != resolved.layout, !resolved.isFallback
    else { return false }
    configuration.assign(SpaceAssignment(role: resolved.role, layout: layout), to: space, in: setup)
    overrides[space] = nil
    return true
  }
}
