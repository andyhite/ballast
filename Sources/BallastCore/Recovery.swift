import CoreGraphics
import Foundation

/// A window identity that outlives a Ballast session: the window-server number plus its
/// process, told apart from a later process that reuses the pid by its start time.
public struct WindowKey: Codable, Hashable, Sendable {
  public let pid: Int32
  /// When the owning process started, in seconds since 1970.
  public let started: Double
  public let number: Int

  public init(pid: Int32, started: Double, number: Int) {
    self.pid = pid
    self.started = started
    self.number = number
  }

  public var id: WindowID { WindowID(pid: pid, number: number) }

  /// A complete window list can prove absence; a known process start can prove PID reuse.
  /// A failed lookup is evidence of neither.
  public func isClosed(started: (Int32) -> Double?, alive: Set<WindowID>?) -> Bool {
    if alive?.contains(id) == false { return true }
    guard let current = started(pid) else { return false }
    return current != self.started
  }
}

/// A window Ballast hid or is about to hide, and the frame to give back.
public struct RecoveryRecord: Codable, Equatable, Sendable {
  public fileprivate(set) var window: WindowKey
  public let restore: CGRect
  /// The verified park; nil for a pending or unverified move.
  public let parked: CGRect?
  /// Older readers require this key. Discard old Dock hides when decoding the state.
  fileprivate let minimized: Bool
  /// Non-nil for Compare: a reachable pane still owes its original geometry and visibility.
  var compareVisible: Bool?

  public init(window: WindowKey, restore: CGRect, parked: CGRect? = nil) {
    self.window = window
    self.restore = restore
    self.parked = parked
    minimized = false
  }

  func retargeted(to host: WindowKey?) -> Self? {
    guard let host, host.pid == window.pid, host.started == window.started else { return nil }
    var record = self
    record.window = host
    return record
  }
}

/// Space membership, order and sizing preferences for surviving windows, plus the
/// records needed to give hidden windows back. Kept apart from editable configuration.
public struct RecoveryState: Codable, Equatable, Sendable {
  /// A Space's saved windows in order, and which of them float or tile on their own. A window
  /// in neither list (a file from before these lists, or one carried from such a file) has no
  /// known float state; see `Recovery.place` for what it gets. A Space's layout is not a
  /// window's float state, so a Floating layout puts nothing in `floating`.
  public struct SavedSpace: Codable, Equatable, Sendable {
    public var id: UInt64
    public var windows: [WindowKey]
    public var floating: [WindowKey]
    public var tiled: [WindowKey]
    /// Windows tied to this Space that Ballast otherwise ignores; never in `windows`.
    public var attached: [WindowKey] = []
    var stackGroups: [SavedStack] = []
    var anchors: [SavedAnchor] = []
    fileprivate var holdsWindows: Bool { !windows.isEmpty || !attached.isEmpty }

    public init(
      id: UInt64, windows: [WindowKey], floating: [WindowKey] = [], tiled: [WindowKey] = [],
      attached: [WindowKey] = []
    ) {
      self.attached = attached
      self.id = id
      self.windows = windows
      self.floating = floating
      self.tiled = tiled
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      id = try c.decode(UInt64.self, forKey: .id)
      windows = try c.decode([WindowKey].self, forKey: .windows)
      floating = try c.decodeIfPresent([WindowKey].self, forKey: .floating) ?? []
      tiled = try c.decodeIfPresent([WindowKey].self, forKey: .tiled) ?? []
      attached = try c.decodeIfPresent([WindowKey].self, forKey: .attached) ?? []
      if var entries = try? c.nestedUnkeyedContainer(forKey: .anchors), !entries.isAtEnd {
        var eligible = Set(windows)
        while !entries.isAtEnd, let entry = try? entries.superDecoder() {
          guard let saved = try? SavedAnchor(from: entry), !saved.anchor.axes.isEmpty,
            eligible.remove(saved.window) != nil
          else { continue }
          anchors.append(saved)
        }
      }
      // A damaged group must never make the emergency restore records unreadable.
      if var groups = try? c.nestedUnkeyedContainer(forKey: .stackGroups) {
        var used = Set(floating)
        while !groups.isAtEnd, let entry = try? groups.superDecoder() {
          guard let group = try? SavedStack(from: entry),
            group.members.count > 1, group.members.contains(group.active),
            used.isDisjoint(with: group.members), Set(group.members).count == group.members.count,
            windows.contains(group.members)
          else { continue }
          stackGroups.append(group)
          used.formUnion(group.members)
        }
      }
    }

    mutating func forget(where gone: (WindowKey) -> Bool) {
      if !stackGroups.isEmpty {
        let closed = Set(windows.filter(gone))
        stackGroups = stackGroups.compactMap { $0.removing(closed) }
      }
      consume(where: gone)
    }

    mutating func consume(where gone: (WindowKey) -> Bool) {
      windows.removeAll(where: gone)
      floating.removeAll(where: gone)
      tiled.removeAll(where: gone)
      attached.removeAll(where: gone)
      anchors.removeAll { gone($0.window) }
    }
  }

  public var spaces: [SavedSpace] = []
  public var shown: UInt64?
  public var hidden: [RecoveryRecord] = []

  public init() {}

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    spaces = try c.decode([SavedSpace].self, forKey: .spaces)
    shown = try c.decodeIfPresent(UInt64.self, forKey: .shown)
    hidden = try c.decode([RecoveryRecord].self, forKey: .hidden)
    hidden.removeAll(where: \.minimized)
  }

  /// A snapshot of the running session. `pending` are windows about to be hidden, with the
  /// frames to restore; `carried` holds what an earlier session left that is not matched yet.
  /// An unmatched window keeps its saved slot among the live ones (`Recovery.interleave`), so
  /// repeated saves and restarts before it returns keep the saved order; one that is live
  /// again is written once, where it is now. Windows `key` cannot name are left out. A
  /// window appears once in `hidden`: the concealer's record first, then the carried one,
  /// which keeps the frame from before the first hide.
  public init(
    model: SpaceModel, shown: SpaceID, concealer: Concealer, pending: [WindowID: CGRect] = [:],
    anchors: [WindowID: WindowAnchor] = [:],
    carried: Recovery = Recovery(), key: (WindowID) -> WindowKey?
  ) {
    self.init(spaces: model.spaces, anchors: anchors, carried: carried, key: key)
    self.shown = shown.rawValue
    let byNumber = { (a: WindowID, b: WindowID) in (a.pid, a.number) < (b.pid, b.number) }
    let hiding = concealer.concealed.keys.sorted(by: byNumber).compactMap {
      id -> RecoveryRecord? in
      guard let key = key(id), let record = concealer.concealed[id] else { return nil }
      return switch record.method {
      case .parked(let frame): RecoveryRecord(window: key, restore: record.restore, parked: frame)
      // Where it is is unknown: carried like a pending hide, adopted from its live frame.
      case .unverified: RecoveryRecord(window: key, restore: record.restore)
      }
    }
    var seen = Set(hiding.map(\.window))
    let left = carried.leftover.hidden.filter { seen.insert($0.window).inserted }
    let moving = pending.keys.sorted(by: byNumber).compactMap { id -> RecoveryRecord? in
      guard concealer.concealed[id] == nil, let key = key(id), let frame = pending[id],
        seen.insert(key).inserted
      else { return nil }
      return RecoveryRecord(window: key, restore: frame)
    }
    hidden = hiding + moving + left
  }

  fileprivate init(
    spaces current: [Space], anchors: [WindowID: WindowAnchor] = [:], carried: Recovery,
    key: (WindowID) -> WindowKey?
  ) {
    let live = current.map { space in
      space.windows.compactMap { id in key(id).map { (id, $0) } }
    }
    let liveAttached = current.map { space in
      space.attached.compactMap { id in key(id) }
    }
    let everywhere = Set(live.joined().map(\.1)).union(liveAttached.joined())
    let unmatched = { (key: WindowKey) in !everywhere.contains(key) }
    spaces = zip(current, zip(live, liveAttached)).map { space, pair in
      let (live, attachedKeys) = pair
      let left = carried.leftover.spaces.first { $0.id == space.id.rawValue }
      var saved = SavedSpace(
        id: space.id.rawValue,
        windows: carried.interleave(left?.windows.filter(unmatched) ?? [], into: live, in: space),
        floating: live.filter { space.floating.contains($0.0) }.map(\.1)
          + (left?.floating.filter(unmatched) ?? []),
        tiled: live.filter { !space.floating.contains($0.0) }.map(\.1)
          + (left?.tiled.filter(unmatched) ?? []),
        attached: attachedKeys + (left?.attached.filter(unmatched) ?? []))
      if !anchors.isEmpty {
        for (id, host) in live {
          guard let anchor = anchors[id] else { continue }
          let record = SavedAnchor(window: host, anchor: anchor)
          if !record.anchor.axes.isEmpty { saved.anchors.append(record) }
        }
      }
      if let left {
        saved.anchors += left.anchors.filter { unmatched($0.window) }
      }
      saved.saveStacks(in: space, live: live, pending: left?.stackGroups ?? [])
      return saved
    }
  }

  /// Count even windows without recovery keys, plus earlier windows still awaiting discovery.
  package func occupiedSpaces(in model: SpaceModel) -> Set<SpaceID> {
    var occupied = Set<SpaceID>()
    for space in model.spaces where !space.windows.isEmpty || !space.attached.isEmpty {
      occupied.insert(space.id)
    }
    for space in spaces where space.holdsWindows { occupied.insert(SpaceID(rawValue: space.id)) }
    return occupied
  }

  /// A plain reload checks the file; Keep My Change checks the result of the edit. On
  /// refusal, Settings must offer destinations from the file, not the uncommitted edit.
  public func stranded(
    by file: ConfigurationStore.File, running: Configuration, after edit: Configuration? = nil,
    resolved: [SpaceID: SpaceID] = [:], live: Set<SpaceID> = []
  ) -> StrandedSpaces? {
    let listed = Set((edit ?? file.configuration).spaceOrder)
    var occupied = live
    for space in spaces where space.holdsWindows { occupied.insert(SpaceID(rawValue: space.id)) }
    let spaces = running.spaces.filter {
      !listed.contains($0.spaceID) && occupied.contains($0.spaceID) && resolved[$0.spaceID] == nil
    }
    return spaces.isEmpty ? nil : StrandedSpaces(spaces: spaces, file: file)
  }

  /// Spaces still holding saved windows that `config` does not list.
  public func missingSpaces(in config: Configuration) -> [UInt64] {
    let listed = Set(config.spaces.map(\.id))
    return spaces.filter { $0.holdsWindows && !listed.contains($0.id) }.map(\.id)
  }

  /// True when a Space still holds a saved window or a hide is still recorded.
  public var holdsWindows: Bool {
    !hidden.isEmpty || spaces.contains(where: \.holdsWindows)
  }

  /// A WindowServer gap cannot prove a hide is stale while Accessibility lists its host.
  package func includingHiddenHosts(in alive: Set<WindowID>?, listed: (WindowID) -> Bool)
    -> Set<WindowID>?
  {
    guard var alive else { return nil }
    for record in hidden {
      let host = record.window.id
      if !alive.contains(host), listed(host) { alive.insert(host) }
    }
    return alive
  }

  /// Use one observation per owner across membership, float flags and restore records,
  /// even if a transient failure makes the process start unavailable.
  mutating func prune(started: (Int32) -> Double?, alive: Set<WindowID>?) {
    var starts: [Int32: Double?] = [:]
    func lookup(_ pid: Int32) -> Double? {
      if let cached = starts[pid] { return cached }
      let value = started(pid)
      starts.updateValue(value, forKey: pid)
      return value
    }
    func gone(_ key: WindowKey) -> Bool { key.isClosed(started: lookup, alive: alive) }
    hidden.removeAll { gone($0.window) }
    for i in spaces.indices { spaces[i].forget(where: gone) }
  }

  /// Emergency restore while Ballast manages nothing. Drop proven closures without counting
  /// them as restores. Keep unverified hides and leave all Space membership and order intact.
  public mutating func restoreHidden(
    screens: [ScreenArea], started: (Int32) -> Double?, alive: Set<WindowID>? = nil,
    client: some ConcealClient
  ) -> [WindowKey] {
    var concealer = Concealer()
    var restored: [WindowKey] = []
    hidden.removeAll { record in
      let start = started(record.window.pid)
      if record.window.isClosed(started: { _ in start }, alive: alive) { return true }
      guard start == record.window.started, client.isAvailable(record.window.pid) else {
        return false
      }
      let back =
        switch concealer.adopt(record, screens: screens, client: client) {
        case .failure: false
        case .success(false): true
        case .success(true):
          (try? concealer.reveal(record.window.id, screens: screens, client: client).get()) != nil
        }
      if back { restored.append(record.window) }
      return back
    }
    return restored
  }

  /// Hands a removed Space's saved windows to the end of `destination`.
  public mutating func moveSpace(_ id: UInt64, into destination: UInt64) {
    if shown == id { shown = destination }
    guard let i = spaces.firstIndex(where: { $0.id == id }) else { return }
    var moved = spaces.remove(at: i)
    if let d = spaces.firstIndex(where: { $0.id == destination }) {
      spaces[d].windows += moved.windows
      spaces[d].floating += moved.floating
      spaces[d].tiled += moved.tiled
      spaces[d].attached += moved.attached
      spaces[d].stackGroups += moved.stackGroups
      spaces[d].anchors += moved.anchors
    } else {
      moved.id = destination
      spaces.append(moved)
    }
  }

  /// Hands each removed Space's saved windows to its destination, in saved Space order, so
  /// two Spaces moving into one arrive in the order they had.
  public mutating func moveSpaces(_ destinations: [SpaceID: SpaceID]) {
    for id in spaces.map(\.id) + (shown.map { [$0] } ?? []) {
      if let into = destinations[SpaceID(rawValue: id)] { moveSpace(id, into: into.rawValue) }
    }
  }
}

/// Occupied Spaces and the exact incoming file whose destinations Settings presents.
public struct StrandedSpaces: Error, Equatable, Sendable, CustomStringConvertible {
  public let spaces: [Configuration.SpaceEntry]
  public let file: ConfigurationStore.File

  /// Preflight against the file the user saw. A destination need not exist in the running
  /// configuration, even when the file replaces its only Space.
  public func holdRemoval(_ destinations: [SpaceID: SpaceID]) throws -> ConfigurationStore.HeldEdit
  {
    guard spaces.allSatisfy({ destinations[$0.spaceID] != nil }) else {
      throw self
    }
    var preview = file.configuration
    try preview.removeSpaces(destinations)
    return .init(
      change: { try $0.removeSpaces(destinations) }, destinations: destinations, file: file.data)
  }

  public var description: String {
    let names = spaces.map { "“\($0.name)”" }.joined(separator: ", ")
    let one = spaces.count == 1
    return "the file removes \(names), which still \(one ? "holds" : "hold") windows. "
      + "Remove \(one ? "it" : "them") in Settings to choose where \(one ? "its" : "their") "
      + "windows go."
  }
}

/// What an earlier session left, matched against live windows as they appear. A saved window
/// matches only the live window with the same number in the same process (pid and start
/// time); titles play no part, so a reused pid or window number never matches.
public struct Recovery: Sendable {
  private struct Slot: Equatable {
    let space: SpaceID
    let rank: Int
  }
  private var placement: [WindowKey: Slot] = [:]
  /// Saved float state per window; absent when the state did not record one.
  private var floats: [WindowKey: Bool] = [:]
  /// Live identities that anchor late arrivals, including new windows at a Space transfer.
  private var placed: [WindowID: WindowKey] = [:]
  /// Failed takeovers so far and when the next try is due, per unresolved record.
  private var schedule: [WindowKey: (failures: Int, due: Double)] = [:]
  /// Pending hides whose physical host changed before takeover succeeded.
  private var owners: [WindowKey: WindowID] = [:]
  /// The parts not matched yet; carried into every save until matched or gone.
  public private(set) var leftover: RecoveryState

  public init(_ state: RecoveryState = RecoveryState()) {
    leftover = state
    // One record per window: the first, which holds the frame from before the first hide.
    var seen = Set<WindowKey>()
    leftover.hidden.removeAll { !seen.insert($0.window).inserted }
    for space in state.spaces {
      indexSlots(in: space)
      for key in space.floating { floats[key] = true }
      for key in space.tiled { floats[key] = false }
    }
  }

  /// Interleaving depends on the original slots and surviving matches, not retry deadlines.
  func sameCheckpoint(as other: Recovery) -> Bool {
    leftover == other.leftover && placed == other.placed && placement == other.placement
  }

  /// Placement and intermediate saves both compare tile ranks, not member offsets.
  /// A detached member must never become a predecessor of its pending siblings.
  private mutating func indexSlots(in space: RecoveryState.SavedSpace) {
    let id = SpaceID(rawValue: space.id)
    for (rank, key) in space.windows.enumerated() {
      placement[key] = Slot(space: id, rank: rank)
    }
    for group in space.stackGroups {
      let slot = placement[group.members[0]]
      for key in group.members.dropFirst() { placement[key] = slot }
    }
  }

  /// The Space shown when the state was saved.
  public var shown: SpaceID? { leftover.shown.map(SpaceID.init(rawValue:)) }

  /// A listing can move a host between two groups, or swap their hosts. Resolve all
  /// moves against the original keys before changing any record or retry deadline.
  public mutating func retarget(
    _ tiles: [WindowID], from previous: (WindowID) -> WindowKey?,
    to current: (WindowID) -> WindowKey?
  ) {
    guard !tiles.isEmpty, !leftover.hidden.isEmpty else { return }
    var outgoing: [WindowKey: WindowKey] = [:]
    var incoming: [WindowKey: (tile: WindowID, old: WindowKey)] = [:]
    for tile in tiles {
      guard let old = previous(tile), let new = current(tile), old != new,
        old.pid == new.pid, old.started == new.started, tile.pid == new.pid
      else { continue }
      incoming[new] = (tile, old)
      if hasPendingHide(old) { outgoing[old] = new }
    }
    guard !incoming.isEmpty else { return }

    // A stationary record keeps its key. No predecessor in that chain can move either.
    for record in leftover.hidden where outgoing[record.window] == nil {
      guard let move = incoming[record.window] else { continue }
      var old = move.old
      // Only the stationary record can be claimed. The blocked predecessors still
      // need their own frames if a confirmed join frees the end of the chain.
      while outgoing.removeValue(forKey: old) != nil,
        let predecessor = incoming.removeValue(forKey: old)
      {
        old = predecessor.old
      }
    }
    let retries = schedule
    for old in outgoing.keys {
      owners[old] = nil
      schedule[old] = nil
    }
    for index in leftover.hidden.indices {
      let old = leftover.hidden[index].window
      if let new = outgoing[old] {
        leftover.hidden[index].window = new
        schedule[new] = retries[old]
      }
      let host = leftover.hidden[index].window
      if let move = incoming[host] { owners[host] = move.tile }
    }
  }

  public mutating func retarget(_ tile: WindowID, from old: WindowKey, to new: WindowKey) {
    retarget([tile], from: { _ in old }, to: { _ in new })
  }

  package func hasPendingHide(_ key: WindowKey?) -> Bool {
    leftover.hidden.contains { $0.window == key }
  }

  func owner(of key: WindowKey) -> WindowID { owners[key] ?? key.id }

  /// Windows that are back (`live`) but whose earlier-session hide is not taken over yet, so
  /// they may still be off screen. Reads only what is recorded.
  public func pending(live: (WindowKey) -> Bool) -> [WindowID] {
    leftover.hidden.filter { live($0.window) }.map { owner(of: $0.window) }
  }

  /// A saved rank can still anchor other windows after this one returned or closed.
  /// Only an unmatched member may claim its old Space.
  private func unmatchedSpace(for key: WindowKey) -> SpaceID? {
    guard let space = placement[key]?.space,
      leftover.spaces.contains(where: { $0.id == space.rawValue && $0.windows.contains(key) })
    else { return nil }
    return space
  }

  /// Placement consumes this window's record so late arrivals cannot undo user changes.
  func pendingAnchor(for key: WindowKey) -> WindowAnchor? {
    guard let space = placement[key]?.space else { return nil }
    return leftover.spaces.first { $0.id == space.rawValue }?
      .anchors.first { $0.window == key }?.anchor
  }

  /// A saved member needs no rule lookup except for an older file's missing float flag.
  public func listingDecision(for key: WindowKey, rule: () -> Adoption) -> Adoption {
    if let space = unmatchedSpace(for: key) {
      return .place(space: space, floating: floats[key] ?? rule().floating)
    }
    return rule()
  }

  /// Takes a newly seen window as attached: back to the Space it was saved in (a member entry
  /// counts, for a window whose rule or role changed since), else `home` (the Space shown where
  /// it opened), else the focused one. True when it went back to a saved Space.
  private mutating func attach(
    _ window: WindowID, key: WindowKey?, home: SpaceID?, in model: inout SpaceModel
  ) -> Bool {
    guard let key else {
      model.adoptAttached(window, into: home.flatMap { model.space($0) == nil ? nil : $0 })
      return false
    }
    let saved =
      unmatchedSpace(for: key)
      ?? leftover.spaces.first { $0.attached.contains(key) }.map { SpaceID(rawValue: $0.id) }
    let target = (saved ?? home).flatMap { model.space($0) == nil ? nil : $0 }
    guard model.adoptAttached(window, into: target), saved != nil, target == saved else {
      return false
    }
    for i in leftover.spaces.indices { leftover.spaces[i].consume { $0 == key } }
    return true
  }

  /// Puts a newly seen window back in the same slot an intermediate save would give it,
  /// floating or tiled as saved. A window that cannot be resized always floats. With no
  /// saved float state (an older file) it takes `fallback`, its adoption rule's float
  /// decision; the rule's Space is never applied.
  /// Only this window moves. False for a window the state does not know.
  public mutating func place(
    _ window: WindowID, key: WindowKey, floating fallback: Bool = false, resizable: Bool = true,
    in model: inout SpaceModel
  ) -> Bool {
    let floating = !resizable || (floats[key] ?? fallback)
    guard let space = unmatchedSpace(for: key), model.adopt(window, into: space, floating: floating)
    else { return false }
    let home = model.space(space)!
    let index = slot(for: key, among: home.windows, in: home)
    model.reorder(window, after: index == 0 ? nil : home.windows[index - 1])
    placed[window] = key
    for i in leftover.spaces.indices {
      leftover.spaces[i].consume { $0 == key }
      guard leftover.spaces[i].id == space.rawValue else { continue }
      if let j = leftover.spaces[i].stackGroups.firstIndex(where: { $0.members.contains(key) }) {
        let stack = leftover.spaces[i].stackGroups[j]
        model.restoreStack(stack, arriving: window, key: key)
        if !stack.members.contains(where: leftover.spaces[i].windows.contains) {
          leftover.spaces[i].stackGroups.remove(at: j)
        }
      }
      // A completed stack can still anchor neighbors, even if it dissolves before they arrive.
      if leftover.spaces[i].windows.isEmpty { model.finishStackRecovery(in: space) }
    }
    return true
  }

  /// Takes a newly listed window: back to its saved Space when the state knows it (`place`),
  /// else where its adoption rule `decision` says; an attached one never becomes a member.
  /// One without a decision joins the focused Space. True when it went back
  /// or a rule placed it: the shown Spaces must then be shown, hidden and arranged again
  /// (`SpaceSession.showShown`, then a tile pass that raises nothing), because a window
  /// that returns late can belong to a hidden Space without any hide record.
  public mutating func adopt(
    _ window: WindowID, key: WindowKey?, as decision: Adoption?, resizable: Bool = true,
    after source: WindowID? = nil, attachedSpace: SpaceID? = nil, in model: inout SpaceModel
  ) -> Bool {
    // A tile whose proven host differs owns that host's pending hide.
    if let key, key.id != window, leftover.hidden.contains(where: { $0.window == key }) {
      owners[key] = window
    }
    if decision == .attach {
      return attach(window, key: key, home: attachedSpace, in: &model)
    }
    // Saved float state wins; the rule's float decision is the fallback for older files.
    if let key,
      place(
        window, key: key, floating: decision?.floating ?? false, resizable: resizable, in: &model)
    {
      return true
    }
    // A floating panel saved by an older build was attached, with no tile rank.
    if let key, decision?.floating == true,
      let index = leftover.spaces.firstIndex(where: { $0.attached.contains(key) }),
      model.adopt(window, into: SpaceID(rawValue: leftover.spaces[index].id), floating: true)
    {
      leftover.spaces[index].consume { $0 == key }
      return true
    }
    if let source {
      if let decision, case .place(.some, _) = decision {
        return model.adopt(window, as: decision)
      }
      let floating = !resizable || decision?.floating == true
      if model.adoptDetached(window, after: source, floating: floating) {
        return true
      }
    }
    if let decision, model.adopt(window, as: decision) { return true }
    model.adopt(window)
    return false
  }

  /// A stack keeps its target's position. Appended members must not anchor late neighbors
  /// at their old ranks. Both reorder(after:) and saveStacks keep the run together.
  /// Rank the logical tile by its original match, even when a different tab now hosts it.
  private func slot(
    for key: WindowKey, among live: some Collection<WindowID>, in space: Space
  ) -> Int {
    guard let target = placement[key] else { return live.count }
    let pending = leftover.spaces.first { $0.id == space.id.rawValue }?.stackGroups ?? []
    var best = -1
    var index = 0
    for (i, id) in live.enumerated() {
      guard let other = placed[id], let spot = placement[other],
        spot.space == target.space, spot.rank < target.rank, spot.rank >= best
      else { continue }
      if let group = space.stackGroup(containing: id), group.members.first != id { continue }
      // Only a surviving match can displace a detached member at the same saved rank.
      if space.restoringStack[other] != id {
        guard spot.rank > best, !pending.contains(where: { $0.members.contains(other) })
        else { continue }
      }
      best = spot.rank
      index = i + 1
      if best == target.rank - 1 { break }
    }
    return index
  }

  /// `live`, a Space's windows as they are now, with its `unmatched` saved windows put back
  /// where they were saved: right after the live window saved nearest before each, else
  /// first. The live windows keep their order, so a user's reorder or move stands.
  func interleave(_ unmatched: [WindowKey], into live: [(WindowID, WindowKey)], in space: Space)
    -> [WindowKey]
  {
    guard !unmatched.isEmpty else { return live.map(\.1) }
    // slots[0] goes first, slots[i + 1] right after live[i].
    var slots = Array(repeating: [WindowKey](), count: live.count + 1)
    let tiles = live.lazy.map(\.0)
    for key in unmatched {
      let index = slot(for: key, among: tiles, in: space)
      slots[index].append(key)
    }
    return slots[0] + live.indices.flatMap { [live[$0].1] + slots[$0 + 1] }
  }

  /// Append whole Spaces as a save just before removal would, including windows still missing
  /// on either side. Only the merged Spaces need new anchors for later saves and arrivals.
  @discardableResult
  public mutating func reconcile(
    _ model: inout SpaceModel, with configuration: Configuration, destinations: [SpaceID: SpaceID],
    key: (WindowID) -> WindowKey?
  ) -> [SpaceID: SpaceID] {
    let before = model.spaces
    let removed = model.reconcile(with: configuration, destinations: destinations)
    guard !removed.isEmpty else { return removed }

    var retargeted: [WindowKey: WindowID] = [:]
    var merged = RecoveryState(spaces: before, carried: self) { tile in
      guard let host = key(tile) else { return nil }
      if host.id != tile { retargeted[host] = tile }
      return host
    }
    merged.moveSpaces(removed)
    leftover.moveSpaces(removed)
    for i in leftover.spaces.indices where !leftover.spaces[i].windows.isEmpty {
      let destination = SpaceID(rawValue: leftover.spaces[i].id)
      guard removed.values.contains(destination),
        let space = merged.spaces.first(where: { $0.id == destination.rawValue })
      else { continue }
      let unmatched = Set(leftover.spaces[i].windows)
      leftover.spaces[i].windows = space.windows.filter(unmatched.contains)
      indexSlots(in: space)
      for key in space.windows where !unmatched.contains(key) {
        placed[retargeted[key] ?? key.id] = key
      }
    }
    return removed
  }

  /// Seconds before the next takeover try after `failures` failed ones: 4, doubling to 64.
  public static func retryDelay(after failures: Int) -> Double {
    Double(1 << min(failures + 1, 6))
  }

  /// Takes over the hides left for windows that are live again (`live`: listed by the same
  /// process, by start time, with the same number) and due at `now`, or every live one with
  /// `force`. Space membership and order are left alone. Returns the windows taken over: true
  /// if `concealer` now holds the record, false if no further action is needed.
  /// A rejected window backs off alone. Only a timeout delays its owner's other records.
  /// Skipping an owner still cooling down in `OwnerGate` does not count as a failure.
  public mutating func retry(
    live: (WindowKey) -> Bool, now: Double, force: Bool = false, concealer: inout Concealer,
    screens: [ScreenArea], client: some ConcealClient
  ) -> [WindowID: Bool] {
    retry(
      listed: { key, _ in live(key) }, canPlace: nil, now: now, force: force,
      concealer: &concealer, screens: screens, client: client)
  }

  mutating func retry(
    listed: (WindowKey, WindowID) -> Bool, canPlace: ((WindowID) -> Bool)?,
    now: Double, force: Bool, concealer: inout Concealer, screens: [ScreenArea],
    client: some ConcealClient
  ) -> [WindowID: Bool] {
    var taken: [WindowID: Bool] = [:]
    var stalled: [Int32: Double] = [:]
    var kept: [RecoveryRecord] = []
    for record in leftover.hidden {
      let key = record.window
      let tile = owner(of: key)
      let due = force || (schedule[key]?.due ?? now) <= now
      let stalledUntil = stalled[key.pid]
      // A sibling timeout can require a cached listing check, never an early AX probe.
      let listingOnly = stalledUntil != nil && canPlace == nil
      guard listingOnly || (due && client.isAvailable(key.pid)),
        listed(key, tile), canPlace?(tile) ?? true
      else {
        kept.append(record)
        continue
      }
      if let until = stalledUntil {
        schedule[key] = (schedule[key]?.failures ?? 0, max(until, schedule[key]?.due ?? until))
        kept.append(record)
        continue
      }
      let result = concealer.adopt(record, as: tile, screens: screens, client: client)
      // A reveal that failed after adopting leaves the window with the concealer.
      if case .failure(let error) = result, concealer.concealed[tile] == nil {
        let failures = (schedule[key]?.failures ?? 0) + 1
        let due = now + Self.retryDelay(after: failures)
        schedule[key] = (failures, due)
        if error == .frame(.unresponsive) { stalled[key.pid] = due }
        kept.append(record)
        continue
      }
      taken[tile] = (try? result.get()) ?? true
      owners[key] = nil
      schedule[key] = nil
    }
    leftover.hidden = kept
    return taken
  }

  /// Show All, quit and updates: reveal every live hide. Return the windows still hidden,
  /// including records not taken over, for the next try or session.
  public mutating func revealAll(
    live: (WindowKey) -> Bool, now: Double, concealer: inout Concealer,
    screens: [ScreenArea], client: some ConcealClient
  ) -> [WindowID] {
    _ = retry(
      live: live, now: now, force: true, concealer: &concealer, screens: screens, client: client)
    var kept = leftover.hidden.map(\.window.id)
    for id in concealer.concealed.keys {
      if case .failure = concealer.reveal(id, screens: screens, client: client) {
        kept.append(id)
      }
    }
    return kept.sorted { ($0.pid, $0.number) < ($1.pid, $1.number) }
  }

  /// Pause leaves hidden apps and user-minimized windows alone. When leaving a paused
  /// session, restore parked frames even in hidden apps without changing visibility.
  public mutating func revealForPause(
    live: (WindowKey) -> Bool, concealer: inout Concealer,
    appHidden: (WindowID) -> Bool, screens: [ScreenArea], client: some ConcealClient,
    leaving: Bool = false
  ) -> [WindowID] {
    // Recheck user intent on retry; the window may have changed since Ballast parked it.
    func ours(_ id: WindowID) -> Bool {
      guard !screens.isEmpty, client.isAvailable(id.pid) else { return false }
      return leaving || (!appHidden(id) && client.isMinimized(id) == .success(false))
    }
    // A carried window need not have joined the live model. Keep its process key until
    // it is back, rather than transferring a failed restore to the live concealer.
    var carried = Concealer()
    leftover.hidden.removeAll { record in
      let key = record.window
      guard live(key), ours(key.id),
        case .success(let hidden) = carried.adopt(record, screens: screens, client: client)
      else { return false }
      if hidden, case .failure = carried.reveal(key.id, screens: screens, client: client) {
        return false
      }
      owners[key] = nil
      schedule[key] = nil
      return true
    }
    var unresolved = Set(leftover.hidden.map(\.window.id))
    for id in concealer.concealed.keys {
      guard ours(id), case .success = concealer.reveal(id, screens: screens, client: client)
      else {
        unresolved.insert(id)
        continue
      }
    }
    return unresolved.sorted { ($0.pid, $0.number) < ($1.pid, $1.number) }
  }

  /// A split during takeover can leave both hosts parked, even if only one was saved.
  mutating func inheritHide(_ window: WindowID, key: WindowKey, from source: WindowID) {
    guard !leftover.hidden.isEmpty else { return }
    if !leftover.hidden.contains(where: { $0.window == key }) {
      guard let original = leftover.hidden.first(where: { owner(of: $0.window) == source }),
        let copy = original.retargeted(to: key)
      else { return }
      leftover.hidden.append(copy)
    }
    owners[key] = window
  }

  mutating func resolveJoins(
    _ delta: WindowDelta, concealer: Concealer, key: (WindowID) -> WindowKey?
  ) {
    guard !delta.newTabHosts.isEmpty || !delta.joined.isEmpty else { return }
    for tile in delta.newTabHosts {
      guard let host = key(tile) else { continue }
      if placement[host] != nil {
        for i in leftover.spaces.indices { leftover.spaces[i].forget { $0 == host } }
      }
      joinHides(nil, into: tile, at: host, concealed: concealer.concealed[tile] != nil)
    }
    for (retired, tile) in delta.joined {
      joinHides(retired, into: tile, at: key(tile), concealed: concealer.concealed[tile] != nil)
    }

    // A join can unblock a simultaneous transfer. Finish it before a split inherits a hide.
    guard !delta.detached.isEmpty, !leftover.hidden.isEmpty else { return }
    var waiting: [WindowID: WindowKey] = [:]
    for record in leftover.hidden {
      let tile = owner(of: record.window)
      if delta.detached[tile] != nil, record.window != key(tile) { waiting[tile] = record.window }
    }
    retarget(Array(waiting.keys), from: { waiting[$0] }, to: key)
  }

  /// The survivor's pending move can be blocked by the retiring host's own record.
  private mutating func joinHides(
    _ retired: WindowID?, into tile: WindowID, at host: WindowKey?, concealed: Bool
  ) {
    guard !leftover.hidden.isEmpty else { return }
    // A forced takeover must not replace the surviving tile's live restore frame.
    if concealed {
      forgetHide(tile)
      return
    }
    guard let host else { return }
    if let previous = leftover.hidden.first(where: {
      $0.window != host && owner(of: $0.window) == tile
        && $0.window.pid == host.pid && $0.window.started == host.started
    }) {
      // Retarget may already have assigned the occupied key to the survivor.
      forgetHide(tile, except: previous.window)
      if let retired { forgetHide(retired) }
      retarget(tile, from: previous.window, to: host)
    } else if hasPendingHide(host) {
      owners[host] = tile
    } else if let retired,
      let old = leftover.hidden.first(where: { owner(of: $0.window) == retired })
    {
      retarget(tile, from: old.window, to: host)
    }
  }

  /// A confirmed AX replacement can reuse the entire saved key before the next retry.
  mutating func retire(_ window: WindowID) {
    placed[window] = nil
    forgetHide(window)
  }

  private mutating func forgetHide(_ window: WindowID, except retained: WindowKey? = nil) {
    leftover.hidden.removeAll { record in
      guard record.window != retained, (owners[record.window] ?? record.window.id) == window
      else { return false }
      owners[record.window] = nil
      schedule[record.window] = nil
      return true
    }
  }

  /// A failed takeover still belongs to its tile. Resolve it before a closed host can
  /// erase the hide, and return the tiles to verify when revealing by physical key.
  package mutating func pruneForPause(
    started: (Int32) -> Double?, alive: Set<WindowID>?,
    tabHost: (WindowID, WindowKey) -> WindowKey?
  ) -> [WindowID: WindowID] {
    var retained = alive
    var tiles: [WindowID: WindowID] = [:]
    for record in leftover.hidden {
      let old = record.window
      let tile = owners[old] ?? old.id
      guard let host = tabHost(tile, old), host.pid == old.pid, host.started == old.started
      else { continue }
      // Checking for closure can promote a surviving tab to host.
      if host != old { retarget(tile, from: old, to: host) }
      tiles[host.id] = tile
      // A missing WindowServer entry alone cannot prove the group closed.
      if alive?.contains(host.id) == false { retained?.insert(host.id) }
    }
    prune(started: started, alive: retained)
    return tiles
  }

  /// Drop only verifiably closed leftovers and their pending retries.
  public mutating func prune(started: (Int32) -> Double?, alive: Set<WindowID>?) {
    let previous = leftover.hidden.count
    leftover.prune(started: started, alive: alive)
    if previous != leftover.hidden.count, !schedule.isEmpty || !owners.isEmpty {
      let pending = Set(leftover.hidden.map(\.window))
      schedule = schedule.filter { pending.contains($0.key) }
      owners = owners.filter { pending.contains($0.key) }
    }
  }
}

/// Reads and atomically writes the recovery state, apart from the configuration file.
public struct RecoveryStore: Sendable {
  public static var defaultURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "Library/Application Support/Ballast/recovery.json")
  }

  public let url: URL

  public init(url: URL = defaultURL) { self.url = url }

  /// A recovery file that exists but cannot be read or decoded. It is left as it is.
  public struct Unreadable: Error, CustomStringConvertible {
    public let url: URL
    public let reason: String
    public var description: String { "\(url.path) cannot be read: \(reason)" }
  }

  /// The saved state; empty only when there is no file. A file that cannot be read or decoded
  /// throws `Unreadable`, so it is never mistaken for an empty session.
  public func load() throws -> RecoveryState {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return RecoveryState()
    } catch {
      throw Unreadable(url: url, reason: error.localizedDescription)
    }
    do {
      return try JSONDecoder().decode(RecoveryState.self, from: data)
    } catch {
      throw Unreadable(url: url, reason: "not a recovery state Ballast can read (\(error))")
    }
  }

  public func save(_ state: RecoveryState) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(state).write(to: url, options: .atomic)
  }

  /// A closed window changes the file but doesn't count as a window we brought back.
  package func restoreRecorded(
    _ restore: (inout RecoveryState) -> [WindowKey], onSaveError: (Error) -> Void
  ) throws -> String {
    var state = try load()
    let previous = state.hidden.count
    let restored = previous == 0 ? 0 : restore(&state).count
    let kept = state.hidden.count
    if kept != previous {
      do {
        try save(state)
      } catch {
        onSaveError(error)
      }
    }
    if restored == 0 && kept == 0 { return "No hidden windows to restore" }
    return "Restored \(restored) hidden window\(restored == 1 ? "" : "s")"
      + (kept == 0 ? "" : "; \(kept) could not be restored yet")
  }

  /// Hands each removed Space's saved windows to its destination, for the next session.
  public func moveSpaces(_ destinations: [SpaceID: SpaceID]) throws {
    guard !destinations.isEmpty else { return }
    var state = try load()
    state.moveSpaces(destinations)
    try save(state)
  }
}

extension Concealer {
  /// Takes over an earlier hide. True transfers the record (including uncertain moves) to
  /// this concealer. False means the window is back and needs no record.
  public mutating func adopt(
    _ record: RecoveryRecord, as tile: WindowID? = nil, screens: [ScreenArea],
    client: some ConcealClient
  ) -> Result<Bool, ConcealError> {
    let window = tile ?? record.window.id
    let minimized: Bool
    let frame: CGRect
    switch client.isMinimized(window).flatMap({ m in client.frame(of: window).map { (m, $0) } }) {
    case .failure(let error): return .failure(.frame(error))
    case .success(let state): (minimized, frame) = state
    }
    if let visible = record.compareVisible {
      // A new minimize belongs to the user. Defer the comparison return until restored.
      guard !minimized, !screens.isEmpty else { return .failure(.frame(.rejected)) }
      if !visible {
        if let parked = record.parked, Self.isParked(parked, on: screens) {
          return client.moveExactly(window, from: frame, to: parked).flatMap { actual in
            guard Self.isParked(actual, on: screens) else { return .failure(.noSafeSpot) }
            insert(window, Concealment(method: .parked(actual), restore: record.restore))
            return .success(true)
          }
        }
        return conceal(window, restore: record.restore, screens: screens, client: client)
      }
      // Re-resolve on today's screens: a home that once fit may now leave a sliver.
      let target = Self.reachable(record.restore, on: screens)
      return client.moveExactly(window, from: frame, to: target).flatMap { actual in
        Self.isReachable(actual, on: screens) ? .success(false) : .failure(.noSafeSpot)
      }
    }
    if Self.isParked(frame, on: screens) {
      insert(window, Concealment(method: .parked(frame), restore: record.restore))
      return .success(true)
    }
    // A pending move may have been clamped somewhere reachable. Let placement decide
    // whether to restore or re-hide it. A user minimize proves neither.
    if screens.isEmpty || minimized
      || (record.parked == nil && !FrameApplier.same(frame, record.restore))
    {
      insert(window, Concealment(method: .unverified, restore: record.restore))
      return .success(true)
    }
    if Self.isReachable(frame, on: screens) { return .success(false) }
    insert(window, Concealment(method: .parked(frame), restore: record.restore))
    return reveal(window, screens: screens, client: client).map { false }
  }
}
