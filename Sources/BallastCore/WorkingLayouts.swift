/// Temporary layout choices (shortcut changes) kept apart from the saved configuration.
///
/// A choice belongs to one Space for the current setup session. Switching Spaces keeps it;
/// a different setup discards every choice. Resizing, maximizing or a display geometry change
/// never changes the `DisplaySetup`, so none of them ends the session. This type lives in
/// memory only, so relaunching drops it, and the only way into a `Configuration` is `save`.
public struct WorkingLayouts: Equatable, Sendable {
  private var overrides: [SpaceID: LayoutName] = [:]
  private var session: DisplaySetup?

  public init() {}

  /// Call with the current setup whenever displays are re-read. A different setup than the
  /// one this session started with discards every temporary layout; the same one keeps them.
  public mutating func sync(setup: DisplaySetup) {
    if let session, session != setup { overrides = [:] }
    session = setup
  }

  /// The layout to apply to `space`: its temporary one, else the saved one in `resolved`.
  public func layout(of space: SpaceID, resolved: ResolvedSpace) -> LayoutName {
    overrides[space] ?? resolved.layout
  }

  /// Sets a temporary layout. Choosing the saved layout again leaves nothing unsaved.
  public mutating func set(_ layout: LayoutName, for space: SpaceID, resolved: ResolvedSpace) {
    overrides[space] = layout == resolved.layout ? nil : layout
  }

  /// True when `space` shows a layout that differs from the saved one.
  public func hasUnsavedChanges(of space: SpaceID, resolved: ResolvedSpace) -> Bool {
    overrides[space].map { $0 != resolved.layout } ?? false
  }

  /// "Save to This Setup": writes `space`'s temporary layout into the saved mapping for the
  /// current setup, touching no other Space and no other setup. A setup that was never saved
  /// gets its current resolved placement for every Space first, so saving one layout does not
  /// move the rest. Returns false when there was nothing unsaved to save.
  @discardableResult
  public mutating func save(
    _ space: SpaceID, resolution: SpaceResolution, setup: DisplaySetup,
    into configuration: inout Configuration
  ) -> Bool {
    guard setup == session, let layout = overrides[space], let resolved = resolution.spaces[space],
      layout != resolved.layout
    else { return false }
    var mapping =
      configuration.mapping(for: setup)
      ?? SetupMapping(
        assignments: resolution.spaces.mapValues {
          SpaceAssignment(role: $0.role, layout: $0.layout)
        })
    mapping.assignments[space] = SpaceAssignment(role: resolved.role, layout: layout)
    configuration.setMapping(mapping, for: setup)
    overrides[space] = nil
    return true
  }
}
