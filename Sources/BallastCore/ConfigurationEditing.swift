/// Edits the Settings window makes. Each keeps every saved setup's assignments keyed by Space
/// ID, so renaming or reordering never moves a Space, and none leaves a dangling reference.
extension Configuration {
  /// Sets the gap between tiled windows, clamped to `gapRange`.
  public mutating func setInnerGap(_ points: Int) {
    innerGap = min(max(points, Self.gapRange.lowerBound), Self.gapRange.upperBound)
  }

  /// Sets the gap between tiled windows and the screen edge, clamped to `gapRange`.
  public mutating func setOuterGap(_ points: Int) {
    outerGap = min(max(points, Self.gapRange.lowerBound), Self.gapRange.upperBound)
  }

  /// Includes or drops `layout` in Cycle Layout. A new one goes last; dropping the only one is
  /// refused. Back to every layout in default order stores nothing.
  public mutating func setCycleFavorite(_ layout: LayoutName, _ included: Bool) {
    var order = cycleOrder
    if included {
      guard !order.contains(layout) else { return }
      order.append(layout)
    } else {
      guard order.count > 1, let i = order.firstIndex(of: layout) else { return }
      order.remove(at: i)
    }
    storeCycle(order)
  }

  /// Moves an included `layout` by `offset` places in the Cycle Layout order, clamped.
  public mutating func moveCycleFavorite(_ layout: LayoutName, by offset: Int) {
    var order = cycleOrder
    guard let i = order.firstIndex(of: layout) else { return }
    order.remove(at: i)
    let target = i + min(max(offset, -i), order.count - i)
    order.insert(layout, at: target)
    storeCycle(order)
  }

  private mutating func storeCycle(_ order: [LayoutName]) {
    cycleLayouts = order == LayoutName.all ? nil : order.map(\.rawValue)
  }

  /// Appends a Space with an ID that was never used before. Without a name it gets the first
  /// "Space N" no other Space has, so names in menus and VoiceOver stay unambiguous. Throws,
  /// changing nothing, once every ID is used.
  @discardableResult
  public mutating func addSpace(named name: String? = nil) throws(SpaceIDsExhausted) -> SpaceID {
    let id = reservedSpaceID
    guard id < .max else { throw SpaceIDsExhausted() }
    let taken = Set(spaces.map(\.name))
    let fallback = ((spaces.count + 1)...).lazy.map { "Space \($0)" }
      .first { !taken.contains($0) }!
    spaces.append(SpaceEntry(id: id, name: name ?? fallback))
    nextSpaceID = id + 1
    return SpaceID(rawValue: id)
  }

  /// Another Space already has the name; nothing was renamed.
  public struct SpaceNameTaken: Error, Equatable, CustomStringConvertible {
    public let name: String
    public var description: String { "Not renamed: another Space is already named “\(name)”" }
  }

  /// Renames a Space. Refuses a name another Space has, so menus and VoiceOver stay
  /// unambiguous; a file that already has duplicates still loads.
  public mutating func renameSpace(_ id: SpaceID, to name: String) throws(SpaceNameTaken) {
    guard let i = spaces.firstIndex(where: { $0.id == id.rawValue }) else { return }
    guard !spaces.contains(where: { $0.id != id.rawValue && $0.name == name }) else {
      throw SpaceNameTaken(name: name)
    }
    spaces[i].name = name
  }

  /// Moves a Space to `position` (clamped) in the global Space order.
  public mutating func moveSpace(_ id: SpaceID, to position: Int) {
    guard let i = spaces.firstIndex(where: { $0.id == id.rawValue }) else { return }
    let entry = spaces.remove(at: i)
    spaces.insert(entry, at: min(max(position, 0), spaces.count))
  }

  /// Where every Space goes under `setup`: its saved mapping, or the default spread for a setup
  /// that was never saved. Reads only; works for setups that are not connected.
  public func resolution(for setup: DisplaySetup) -> SpaceResolution {
    SpaceMapper.resolve(
      setup: setup, spaceOrder: spaceOrder, focused: nil, saved: mapping(for: setup))
  }

  /// Saves `assignment` for `space` in `setup` only. A setup that was never saved first gets
  /// its resolved placement for every Space, so assigning one Space does not move the rest.
  public mutating func assign(
    _ assignment: SpaceAssignment, to space: SpaceID, in setup: DisplaySetup
  ) {
    var mapping =
      mapping(for: setup)
      ?? SetupMapping(
        assignments: resolution(for: setup).spaces.mapValues {
          SpaceAssignment(role: $0.role, layout: $0.layout)
        })
    mapping.assignments[space] = assignment
    setMapping(mapping, for: setup)
  }

  public enum AssignmentError: Error, Equatable, CustomStringConvertible {
    case spaceRemoved
    case noDisplay

    public var description: String {
      switch self {
      case .spaceRemoved: "the Space is no longer in the configuration file"
      case .noDisplay:
        "the Space has no display in this setup yet; choose one in Settings › Spaces"
      }
    }
  }

  /// Sets one field of `space`'s assignment in `setup`, keeping the other field as this
  /// configuration resolves it, so replaying the edit over a changed file changes only that
  /// field. Only a display choice can turn a fallback into a saved assignment.
  public mutating func assign<T>(
    _ field: WritableKeyPath<SpaceAssignment, T>, _ value: T, to space: SpaceID,
    in setup: DisplaySetup
  ) throws(AssignmentError) {
    guard let resolved = resolution(for: setup).spaces[space] else { throw .spaceRemoved }
    guard !resolved.isFallback || field == \SpaceAssignment.role else { throw .noDisplay }
    var next = SpaceAssignment(role: resolved.role, layout: resolved.layout)
    next[keyPath: field] = value
    assign(next, to: space, in: setup)
  }

  /// What removing a Space hands to its destination.
  public struct SpaceRemoval: Equatable, Sendable {
    /// Bundle IDs of app rules that now target the destination.
    public var rules: [String] = []
    /// Shortcut actions retargeted to the destination.
    public var shortcuts: [String] = []
    /// Shortcut actions dropped because the destination already has that action bound.
    public var droppedShortcuts: [String] = []
  }

  public enum SpaceRemovalError: Error, Equatable, CustomStringConvertible {
    case lastSpace
    case invalidDestination

    public var description: String {
      switch self {
      case .lastSpace: "the last Space cannot be removed"
      case .invalidDestination: "the Space chosen for its windows is gone or being removed too"
      }
    }
  }

  /// Removes `id`, carrying its app rules and Space shortcuts to `destination`, and drops it
  /// from every setup. Refuses to remove the last Space or to target itself or an unknown Space.
  @discardableResult
  public mutating func removeSpace(_ id: SpaceID, into destination: SpaceID)
    throws(SpaceRemovalError) -> SpaceRemoval
  {
    let ids = Set(spaces.map(\.id))
    guard ids.count > 1 else { throw .lastSpace }
    guard id != destination, ids.contains(id.rawValue), ids.contains(destination.rawValue) else {
      throw .invalidDestination
    }
    var removal = SpaceRemoval()
    nextSpaceID = reservedSpaceID
    spaces.removeAll { $0.id == id.rawValue }
    for i in setups.indices { setups[i].spaces.removeAll { $0.space == id.rawValue } }
    for i in appRules.indices where appRules[i].space == id.rawValue {
      appRules[i].space = destination.rawValue
      removal.rules.append(appRules[i].bundleID)
    }
    var actions = Set(shortcuts.map(\.action))
    shortcuts = shortcuts.compactMap { shortcut in
      guard shortcut.space == id.rawValue,
        let marker = shortcut.action.range(of: "-space-", options: .backwards)
      else { return shortcut }
      let action = String(shortcut.action[..<marker.upperBound]) + "\(destination.rawValue)"
      guard !actions.contains(action) else {
        removal.droppedShortcuts.append(shortcut.action)
        return nil
      }
      actions.insert(action)
      removal.shortcuts.append(shortcut.action)
      return Shortcut(action: action, keys: shortcut.keys)
    }
    return removal
  }

  /// Removes each Space in `destinations` into its destination, in Space order, and returns
  /// what they carried. One this configuration no longer lists (a file edited elsewhere already
  /// dropped it) only keeps its ID reserved. Refuses a destination that is unlisted or removed.
  @discardableResult
  public mutating func removeSpaces(_ destinations: [SpaceID: SpaceID])
    throws(SpaceRemovalError) -> SpaceRemoval
  {
    let ids = Set(spaces.map(\.id))
    for into in destinations.values
    where !ids.contains(into.rawValue) || destinations[into] != nil {
      throw .invalidDestination
    }
    var edited = self
    var removal = SpaceRemoval()
    for id in spaceOrder {
      guard let into = destinations[id] else { continue }
      let carried = try edited.removeSpace(id, into: into)
      removal.rules += carried.rules
      removal.shortcuts += carried.shortcuts
      removal.droppedShortcuts += carried.droppedShortcuts
    }
    if let top = destinations.keys.lazy.map(\.rawValue).max() {
      edited.nextSpaceID = max(reservedSpaceID, Self.reservation(after: top))
    }
    self = edited
    return removal
  }
}

extension DisplaySetup {
  /// The four setups a laptop moves between, shown in Settings even when not connected.
  public static let common = [
    DisplaySetup(hasBuiltIn: true, externalCount: 0),
    DisplaySetup(hasBuiltIn: true, externalCount: 1),
    DisplaySetup(hasBuiltIn: false, externalCount: 1),
    DisplaySetup(hasBuiltIn: true, externalCount: 2),
  ]

  public var title: String {
    switch (hasBuiltIn, externalCount) {
    case (true, 0): "Laptop Only"
    case (true, 1): "Laptop + External Display"
    case (true, let n): "Laptop + \(n) External Displays"
    case (false, 1): "External Display Only"
    case (false, let n): "\(n) External Displays"
    }
  }

  /// A label someone can match to a physical screen.
  public func title(of role: ScreenRole) -> String {
    switch role {
    case .builtIn: "Built-in Display"
    case .external where externalCount == 1: "External Display"
    case .external(1): "Left External Display"
    case .external(let n) where n == externalCount: "Right External Display"
    case .external(let n): "External Display \(n) from Left"
    }
  }
}

/// The Remove sheet names sources from the running configuration, but a refused reload
/// supplies both the destinations and the rules and shortcuts that would actually change.
public struct SpaceRemovalSelection {
  public let removing: [SpaceID]
  public let destinations: [Configuration.SpaceEntry]
  public let choices: [SpaceID: SpaceID]
  public let carried: Configuration.SpaceRemoval?

  public init(
    removing space: SpaceID, running: Configuration, stranded: StrandedSpaces?,
    picks: [SpaceID: SpaceID]
  ) {
    var preview = stranded?.file.configuration ?? running
    var ids = Set(stranded?.spaces.map(\.id) ?? [])
    ids.insert(space.rawValue)
    removing = running.spaceOrder.filter { ids.contains($0.rawValue) }
    destinations = preview.spaces.filter { !ids.contains($0.id) }
    // Only a plain removal defaults to the first other Space.
    let fallback = stranded == nil ? destinations.first?.spaceID : nil
    choices = removing.reduce(into: [:]) { $0[$1] = picks[$1] ?? fallback }
    carried = choices.count == removing.count ? try? preview.removeSpaces(choices) : nil
  }
}
