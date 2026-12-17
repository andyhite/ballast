/// Stable identity of a Space. Never reused and independent of the Space's name.
public struct SpaceID: Hashable, Sendable, CustomStringConvertible, Identifiable {
  public var id: Self { self }
  public let rawValue: UInt64
  public var description: String { "space-\(rawValue)" }
}

/// Live identity of a managed window: owning process plus a per-process window number,
/// so two windows of the same app stay distinct.
public struct WindowID: Hashable, Sendable {
  public let pid: Int32
  public let number: Int

  public init(pid: Int32, number: Int) {
    self.pid = pid
    self.number = number
  }
}

/// Read-only view of one Space. Only `SpaceModel` can change it.
public struct Space: Equatable, Sendable, Identifiable {
  public let id: SpaceID
  public internal(set) var name: String
  /// Every member window, floating ones included, in Space order.
  public internal(set) var windows: [WindowID] = []
  public internal(set) var floating: Set<WindowID> = []
  /// Windows tied to this Space (concealed and revealed with it) that Ballast otherwise ignores:
  /// never in `windows`, `recency`, `floating` or a stack.
  public internal(set) var attached: [WindowID] = []
  /// Disjoint tiled runs. `windows` determines the order between groups.
  public internal(set) var stackGroups: [StackGroup] = []
  /// Stack matches anchor late arrivals in this Space. An individual move retires the match.
  var restoringStack: [WindowKey: WindowID] = [:]
  /// Optional matches, independent of exact host recovery. A lone match is not a group.
  var sessionStackMembers: Set<WindowID> = []
  /// Members, most recently focused first.
  public internal(set) var recency: [WindowID] = []

  /// The window to focus when this Space is shown.
  public var lastFocus: WindowID? {
    guard let recent = recency.first else { return nil }
    return stackGroup(containing: recent)?.active ?? recent
  }
}

/// The single owner of Space identity, window membership, window order and focus.
/// Every change goes through its methods; everything else reads value copies.
public struct SpaceModel: Equatable, Sendable {
  public private(set) var spaces: [Space]
  public private(set) var focusedSpace: SpaceID {
    didSet { if focusedSpace != oldValue { previousSpace = oldValue } }
  }
  /// The Space focused before the current one, for "previous Space". Nil once it is removed.
  public private(set) var previousSpace: SpaceID?
  /// Global focus history is independent of the per-Space order populated on adoption.
  private var focusedWindow: WindowID?
  public private(set) var previousWindow: WindowID?
  private var location: [WindowID: SpaceID] = [:]
  private var nextID: UInt64

  /// Creates one Space per name, focusing the first. Empty input uses the default Spaces.
  public init(names: [String]) {
    guard !names.isEmpty else {
      self = SpaceModel(configuration: .defaults)
      return
    }
    spaces = names.enumerated().map {
      Space(id: SpaceID(rawValue: UInt64($0.offset)), name: $0.element)
    }
    focusedSpace = SpaceID(rawValue: 0)
    nextID = UInt64(names.count)
  }

  /// One Space per configured entry, with the configuration's IDs, focusing the first.
  public init(configuration: Configuration) {
    guard let first = configuration.spaces.first else {
      self = SpaceModel(configuration: .defaults)
      return
    }
    spaces = configuration.spaces.map { Space(id: SpaceID(rawValue: $0.id), name: $0.name) }
    focusedSpace = SpaceID(rawValue: first.id)
    nextID = configuration.reservedSpaceID
  }

  public var spaceOrder: [SpaceID] { spaces.map(\.id) }

  public func space(_ id: SpaceID) -> Space? { spaces.first { $0.id == id } }

  public func spaceID(containing window: WindowID) -> SpaceID? { location[window] }

  /// Whether `window` is attached to a Space rather than a managed member of it.
  public func isAttached(_ window: WindowID) -> Bool {
    spaceIndex(containing: window).map { spaces[$0].attached.contains(window) } ?? false
  }

  /// The Space of a managed member: nil for an untracked or attached window.
  public func memberSpaceID(containing window: WindowID) -> SpaceID? {
    isAttached(window) ? nil : location[window]
  }

  /// The window that should hold focus now, if the focused Space has any.
  public var focusTarget: WindowID? { space(focusedSpace)?.lastFocus }

  // MARK: Spaces

  /// Appends an empty Space with an ID never used before. Throws, changing nothing, once every
  /// ID is used (`UInt64.max` is never handed out).
  @discardableResult
  public mutating func addSpace(named name: String) throws(SpaceIDsExhausted) -> SpaceID {
    guard nextID < .max else { throw SpaceIDsExhausted() }
    let id = SpaceID(rawValue: nextID)
    nextID += 1
    spaces.append(Space(id: id, name: name))
    return id
  }

  @discardableResult
  public mutating func rename(_ id: SpaceID, to name: String) -> Bool {
    guard let i = index(of: id) else { return false }
    spaces[i].name = name
    return true
  }

  /// Moves a Space to `position` in the Space order (clamped).
  @discardableResult
  public mutating func moveSpace(_ id: SpaceID, to position: Int) -> Bool {
    guard let i = index(of: id) else { return false }
    let space = spaces.remove(at: i)
    spaces.insert(space, at: clamp(position, spaces.count))
    return true
  }

  /// Removes a Space, moving its windows to the end of `destination` in order, floats kept.
  /// The destination's focus target stays its own. Refuses the last Space or a bad destination.
  @discardableResult
  public mutating func removeSpace(_ id: SpaceID, into destination: SpaceID) -> Bool {
    guard spaces.count > 1, id != destination, let i = index(of: id),
      let d = index(of: destination)
    else { return false }
    let gone = spaces[i]
    spaces[d].windows += gone.windows
    spaces[d].recency += gone.recency
    spaces[d].floating.formUnion(gone.floating)
    spaces[d].attached += gone.attached
    spaces[d].stackGroups += gone.stackGroups
    spaces[d].restoringStack.merge(gone.restoringStack) { current, _ in current }
    for window in gone.windows + gone.attached { location[window] = destination }
    if focusedSpace == id { focusedSpace = destination }
    if previousSpace == id { previousSpace = nil }
    spaces.remove(at: i)
    return true
  }

  @discardableResult
  public mutating func focusSpace(_ id: SpaceID) -> Bool {
    guard let i = index(of: id) else { return false }
    focusedSpace = id
    if let target = spaces[i].lastFocus { recordFocus(target) }
    return true
  }

  /// Follows `configuration`'s Spaces by ID: names and order become its own and new IDs join
  /// empty, so no window is adopted again. A Space it no longer lists hands its windows to
  /// `destinations[id]`; an empty one just goes. One still holding windows with no destination
  /// stays, last, so no window loses its Space. Returns where each removed Space's windows went.
  @discardableResult
  public mutating func reconcile(
    with configuration: Configuration, destinations: [SpaceID: SpaceID] = [:]
  ) -> [SpaceID: SpaceID] {
    let order = configuration.spaceOrder
    for entry in configuration.spaces {
      let id = SpaceID(rawValue: entry.id)
      if let i = index(of: id) {
        spaces[i].name = entry.name
      } else {
        spaces.append(Space(id: id, name: entry.name))
      }
    }
    let listed = Set(order)
    var removed: [SpaceID: SpaceID] = [:]
    for space in spaces where !listed.contains(space.id) {
      let empty = space.windows.isEmpty && space.attached.isEmpty
      guard var into = destinations[space.id] ?? (empty ? order.first : nil) else { continue }
      // Only successful removals form links, so each hop leads to a later removal or a survivor.
      while let next = removed[into] { into = next }
      if removeSpace(space.id, into: into) { removed[space.id] = into }
    }
    for (id, destination) in removed {
      var final = destination
      while let next = removed[final] { final = next }
      removed[id] = final
    }
    spaces = order.compactMap(space) + spaces.filter { !listed.contains($0.id) }
    nextID = max(
      nextID, configuration.nextSpaceID ?? 0,
      Configuration.reservation(after: order.map(\.rawValue).max()))
    return removed
  }

  // MARK: Windows

  /// Starts tracking a window at the end of a Space (default: the focused one).
  /// A window already tracked is left where it is, so repeated notifications are harmless.
  @discardableResult
  public mutating func adopt(_ window: WindowID, into id: SpaceID? = nil, floating: Bool = false)
    -> Bool
  {
    guard location[window] == nil, let i = index(of: id ?? focusedSpace) else { return false }
    spaces[i].windows.append(window)
    spaces[i].recency.append(window)
    if floating { spaces[i].floating.insert(window) }
    location[window] = spaces[i].id
    return true
  }

  /// Ties a window to a Space (default: the focused one) without making it a member.
  @discardableResult
  public mutating func adoptAttached(_ window: WindowID, into id: SpaceID? = nil) -> Bool {
    guard location[window] == nil, let i = index(of: id ?? focusedSpace) else { return false }
    spaces[i].attached.append(window)
    location[window] = spaces[i].id
    return true
  }

  /// Stops tracking a closed window. The Space's next focus is its most recently focused
  /// remaining window.
  @discardableResult
  public mutating func remove(_ window: WindowID) -> Bool {
    guard let i = spaceIndex(containing: window), spaces[i].validStacks else { return false }
    detach(window, from: i)
    location[window] = nil
    if focusedWindow == window { focusedWindow = nil }
    if previousWindow == window { previousWindow = nil }
    return true
  }

  /// Explicitly moves a window to another Space, at `position` (clamped) or the end.
  /// It becomes the destination's focus target; the source falls back to its next most recent.
  @discardableResult
  public mutating func move(_ window: WindowID, to id: SpaceID, at position: Int? = nil) -> Bool {
    guard position != nil || location[window] != id else { return false }
    return transfer(window, to: id, at: position, recency: 0)
  }

  /// Explicitly moves the whole stack containing `window` to the end of another Space, keeping
  /// member order and the active member. The group stays one run there and its members become
  /// the destination's most recent, in their old order. Refuses an ungrouped window, an
  /// unknown or same Space.
  @discardableResult
  public mutating func moveGroup(containing window: WindowID, to id: SpaceID) -> Bool {
    guard let from = spaceIndex(containing: window), let to = index(of: id), from != to,
      spaces[from].validStacks, spaces[to].validStacks,
      let g = spaces[from].groupIndex(containing: window)
    else { return false }
    let group = spaces[from].stackGroups.remove(at: g)
    let moved = Set(group.members)
    spaces[from].stopRestoring(group.members)
    spaces[from].windows.removeAll { moved.contains($0) }
    let recent = spaces[from].recency.filter { moved.contains($0) }
    spaces[from].recency.removeAll { moved.contains($0) }
    spaces[to].windows += group.members
    spaces[to].recency.insert(contentsOf: recent, at: 0)
    spaces[to].stackGroups.append(group)
    for member in group.members { location[member] = id }
    return true
  }

  /// A precise drop keeps each surviving member's focus history. Only an exchange
  /// inherits the departing window's rank; an insertion does not take focus.
  mutating func transfer(
    _ window: WindowID, to id: SpaceID, at position: Int?, recency: Int?
  ) -> Bool {
    guard let from = spaceIndex(containing: window), let to = index(of: id) else { return false }
    if spaces[from].attached.contains(window) {
      guard from != to else { return false }
      spaces[from].attached.removeAll { $0 == window }
      spaces[to].attached.append(window)
      location[window] = id
      return true
    }
    if from == to { return reorder(window, to: position ?? spaces[to].windows.count) }
    guard spaces[from].validStacks, spaces[to].validStacks,
      spaces[from].windows.contains(window)
    else { return false }
    let wasFloating = spaces[from].floating.contains(window)
    detach(window, from: from)
    spaces[to].insert(window, at: position ?? spaces[to].windows.count)
    let rank = recency ?? spaces[to].recency.count
    spaces[to].recency.insert(window, at: rank)
    if wasFloating { spaces[to].floating.insert(window) }
    location[window] = id
    return true
  }

  /// Moves a window to `position` (clamped) within its own Space.
  @discardableResult
  public mutating func reorder(_ window: WindowID, to position: Int) -> Bool {
    guard let i = spaceIndex(containing: window), spaces[i].validStacks,
      let old = spaces[i].windows.firstIndex(of: window)
    else { return false }
    let slot = clamp(position, spaces[i].windows.count - 1)
    if old == slot { return true }
    spaces[i].leaveStack(window)
    spaces[i].windows.remove(at: old)
    spaces[i].insert(window, at: slot, movingLeft: slot < old)
    return true
  }

  /// Moves a window right after `anchor` in its own Space, or first when `anchor` is nil or
  /// not in that Space.
  @discardableResult
  public mutating func reorder(_ window: WindowID, after anchor: WindowID?) -> Bool {
    guard let i = spaceIndex(containing: window), !isAttached(window) else { return false }
    if window == anchor { return false }
    guard let anchor else { return reorder(window, to: 0) }
    let last = spaces[i].stackGroup(containing: anchor)?.members.last ?? anchor
    guard let index = spaces[i].windows.firstIndex(of: last) else { return reorder(window, to: 0) }
    guard let old = spaces[i].windows.firstIndex(of: window), spaces[i].validStacks
    else { return false }
    if old == index { return true }
    return reorder(window, to: old < index ? index : index + 1)
  }

  /// Track boundaries operate on layout slots, not on individual members of a stack.
  public mutating func reorderTile(_ window: WindowID, after anchor: WindowID?) {
    guard let i = spaceIndex(containing: window),
      let group = spaces[i].stackGroup(containing: window)
    else {
      reorder(window, after: anchor)
      return
    }
    if let anchor, group.members.contains(anchor) { return }
    guard spaces[i].validStacks, let range = spaces[i].run(of: group) else { return }
    spaces[i].windows.removeSubrange(range)
    let last = anchor.map { spaces[i].stackGroup(containing: $0)?.members.last ?? $0 }
    let position = last.flatMap { spaces[i].windows.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
    spaces[i].windows.insert(contentsOf: group.members, at: position)
  }

  /// Exchanges two windows' places in Space order. Both must share a Space.
  @discardableResult
  public mutating func swap(_ a: WindowID, _ b: WindowID) -> Bool {
    guard a != b, let i = spaceIndex(containing: a), location[b] == spaces[i].id,
      !isAttached(a), !isAttached(b),
      spaces[i].validStacks, spaces[i].windows.contains(a), spaces[i].windows.contains(b),
      spaces[i].stackGroup(containing: a)?.members.contains(b) != true
    else { return false }
    detachFromGroup(a)
    detachFromGroup(b)
    guard let x = spaces[i].windows.firstIndex(of: a), let y = spaces[i].windows.firstIndex(of: b)
    else { return false }
    spaces[i].windows.swapAt(x, y)
    return true
  }

  /// Records that a managed window gained focus; its Space becomes the focused Space.
  /// An attached window only moves the focused Space: it joins no focus history.
  /// Untracked windows (panels, dialogs) are ignored.
  @discardableResult
  public mutating func focus(_ window: WindowID) -> Bool {
    guard let i = spaceIndex(containing: window) else { return false }
    if spaces[i].attached.contains(window) {
      focusedSpace = spaces[i].id
      return true
    }
    if let group = spaces[i].groupIndex(containing: window) {
      spaces[i].stackGroups[group].active = window
    }
    spaces[i].recency.removeAll { $0 == window }
    spaces[i].recency.insert(window, at: 0)
    focusedSpace = spaces[i].id
    recordFocus(window)
    return true
  }

  @discardableResult
  public mutating func setFloating(_ window: WindowID, _ floating: Bool) -> Bool {
    guard let i = spaceIndex(containing: window), !isAttached(window), spaces[i].validStacks
    else { return false }
    if floating {
      detachFromGroup(window)
      spaces[i].floating.insert(window)
    } else {
      spaces[i].floating.remove(window)
    }
    return true
  }

  // MARK: Stack groups

  mutating func restoreStack(_ saved: SavedStack, arriving window: WindowID, key: WindowKey) {
    guard let i = spaceIndex(containing: window), !isAttached(window) else { return }
    spaces[i].restoreStack(saved, arriving: window, key: key)
  }

  mutating func finishStackRecovery(in space: SpaceID) {
    guard let i = index(of: space) else { return }
    spaces[i].restoringStack.removeAll()
  }

  mutating func linkSessionMember(_ window: WindowID) {
    guard let i = spaceIndex(containing: window), !spaces[i].floating.contains(window),
      !isAttached(window)
    else {
      return
    }
    spaces[i].sessionStackMembers.insert(window)
  }

  /// Exact recovery and late matches can form separate runs of the same saved stack.
  mutating func restoreSessionStack(_ members: [WindowID], selected: WindowID?) -> Bool {
    guard members.count > 1, let first = members.first, let i = spaceIndex(containing: first),
      spaces[i].validStacks, selected.map(members.contains) ?? true
    else { return false }
    let space = spaces[i]
    let existing = members.lazy.compactMap { space.stackGroup(containing: $0) }.first
    guard existing?.members != members,
      members.allSatisfy({
        location[$0] == spaces[i].id && !spaces[i].floating.contains($0)
          && !spaces[i].attached.contains($0)
      })
    else { return false }
    let claimed = Set(members)
    guard claimed.count == members.count, claimed.isSubset(of: space.windows) else { return false }
    for group in space.stackGroups where !claimed.isDisjoint(with: group.members) {
      // Never absorb an unclaimed sibling or undo a change to a run's order.
      guard members.filter(group.members.contains) == group.members else { return false }
    }
    let anchor = existing?.members.first ?? first
    guard let index = space.windows.firstIndex(of: anchor) else { return false }
    let start = space.windows[..<index].count { !claimed.contains($0) }
    spaces[i].windows.removeAll(where: claimed.contains)
    spaces[i].windows.insert(contentsOf: members, at: start)
    spaces[i].stackGroups.removeAll { !claimed.isDisjoint(with: $0.members) }
    spaces[i].stackGroups.append(StackGroup(members: members, active: selected ?? first))
    return true
  }

  /// Append one tiled window to the target's run and select it without taking focus.
  @discardableResult
  public mutating func group(_ source: WindowID, with target: WindowID) -> Bool {
    guard let i = spaceIndex(containing: source), location[target] == spaces[i].id,
      !isAttached(source), !isAttached(target)
    else {
      return false
    }
    return spaces[i].group(source, with: target)
  }

  @discardableResult
  public mutating func selectInGroup(_ window: WindowID) -> Bool {
    guard let i = spaceIndex(containing: window),
      let group = spaces[i].groupIndex(containing: window)
    else { return false }
    spaces[i].stackGroups[group].active = window
    return true
  }

  @discardableResult
  public mutating func cycleGroup(containing window: WindowID, direction: StackGroup.Direction)
    -> WindowID?
  {
    guard let i = spaceIndex(containing: window),
      let group = spaces[i].groupIndex(containing: window), spaces[i].validStacks
    else { return nil }
    return spaces[i].stackGroups[group].cycle(direction)
  }

  @discardableResult
  public mutating func detachFromGroup(_ window: WindowID) -> Bool {
    guard let i = spaceIndex(containing: window),
      let old = spaces[i].windows.firstIndex(of: window)
    else { return false }
    guard let group = spaces[i].stackGroup(containing: window) else {
      // A lone recovered member can still be waiting for its siblings.
      spaces[i].leaveStack(window)
      return false
    }
    guard let range = spaces[i].run(of: group) else { return false }
    spaces[i].leaveStack(window)
    spaces[i].windows.remove(at: old)
    spaces[i].windows.insert(window, at: range.upperBound - 1)
    return true
  }

  /// The members are already in order at the group's position.
  @discardableResult
  public mutating func ungroup(containing window: WindowID) -> Bool {
    guard let i = spaceIndex(containing: window),
      let group = spaces[i].groupIndex(containing: window)
    else { return false }
    let removed = spaces[i].stackGroups.remove(at: group)
    spaces[i].stopRestoring(removed.members)
    return true
  }

  // MARK: Private

  private mutating func recordFocus(_ window: WindowID) {
    guard focusedWindow != window else { return }
    if let focusedWindow { previousWindow = focusedWindow }
    if previousWindow == window { previousWindow = nil }
    focusedWindow = window
  }

  private func index(of id: SpaceID) -> Int? { spaces.firstIndex { $0.id == id } }

  private func spaceIndex(containing window: WindowID) -> Int? {
    location[window].flatMap(index(of:))
  }

  private mutating func detach(_ window: WindowID, from i: Int) {
    spaces[i].leaveStack(window)
    spaces[i].windows.removeAll { $0 == window }
    spaces[i].recency.removeAll { $0 == window }
    spaces[i].floating.remove(window)
    spaces[i].attached.removeAll { $0 == window }
  }

  private func clamp(_ position: Int, _ count: Int) -> Int { min(max(position, 0), count) }
}
