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
}

/// A window Ballast hid or is about to hide, and the frame to give back.
public struct RecoveryRecord: Codable, Equatable, Sendable {
  public let window: WindowKey
  public let restore: CGRect
  /// Where Ballast parked it; `nil` when minimized, or written before the hide happened.
  public let parked: CGRect?
  /// True only for a confirmed minimize by an earlier build.
  public let minimized: Bool

  public init(window: WindowKey, restore: CGRect, parked: CGRect? = nil, minimized: Bool = false) {
    self.window = window
    self.restore = restore
    self.parked = parked
    self.minimized = minimized
  }
}

/// The least Ballast needs to give windows back after a crash or lost permission:
/// each Space's window order, the shown Space and every window Ballast hid. Kept apart from
/// the editable configuration; not a backup of anything else.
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

    public init(
      id: UInt64, windows: [WindowKey], floating: [WindowKey] = [], tiled: [WindowKey] = []
    ) {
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
    }

    mutating func forget(where gone: (WindowKey) -> Bool) {
      windows.removeAll(where: gone)
      floating.removeAll(where: gone)
      tiled.removeAll(where: gone)
    }
  }

  public var spaces: [SavedSpace] = []
  public var shown: UInt64?
  public var hidden: [RecoveryRecord] = []

  public init() {}

  /// A snapshot of the running session. `pending` are windows about to be hidden, with the
  /// frames to restore; `carried` is what an earlier session left that is not matched yet.
  /// Windows `key` cannot name are left out. A window appears once: the concealer's record
  /// first, then the carried one, which keeps the frame from before the first hide.
  public init(
    model: SpaceModel, shown: SpaceID, concealer: Concealer, pending: [WindowID: CGRect] = [:],
    carried: RecoveryState = RecoveryState(), key: (WindowID) -> WindowKey?
  ) {
    spaces = model.spaces.map { space in
      let carried = carried.spaces.first { $0.id == space.id.rawValue }
      let live = space.windows.compactMap { id in key(id).map { (id, $0) } }
      return SavedSpace(
        id: space.id.rawValue,
        windows: live.map(\.1) + (carried?.windows ?? []),
        floating: live.filter { space.floating.contains($0.0) }.map(\.1)
          + (carried?.floating ?? []),
        tiled: live.filter { !space.floating.contains($0.0) }.map(\.1) + (carried?.tiled ?? []))
    }
    self.shown = shown.rawValue
    let byNumber = { (a: WindowID, b: WindowID) in (a.pid, a.number) < (b.pid, b.number) }
    let hiding = concealer.concealed.keys.sorted(by: byNumber).compactMap {
      id -> RecoveryRecord? in
      guard let key = key(id), let record = concealer.concealed[id] else { return nil }
      return switch record.method {
      case .parked(let frame): RecoveryRecord(window: key, restore: record.restore, parked: frame)
      case .minimized: RecoveryRecord(window: key, restore: record.restore, minimized: true)
      // Where it is is unknown: carried like a pending hide, adopted from its live frame.
      case .unverified: RecoveryRecord(window: key, restore: record.restore)
      }
    }
    var seen = Set(hiding.map(\.window))
    let left = carried.hidden.filter { seen.insert($0.window).inserted }
    let moving = pending.keys.sorted(by: byNumber).compactMap { id -> RecoveryRecord? in
      guard concealer.concealed[id] == nil, let key = key(id), let frame = pending[id],
        seen.insert(key).inserted
      else { return nil }
      return RecoveryRecord(window: key, restore: frame)
    }
    hidden = hiding + moving + left
  }

  /// A plain reload checks the file; Keep My Change checks the result of the edit. On
  /// refusal, Settings must offer destinations from the file, not the uncommitted edit.
  public func stranded(
    by file: ConfigurationStore.File, running: Configuration, after edit: Configuration? = nil,
    resolved: [SpaceID: SpaceID] = [:]
  ) -> StrandedSpaces? {
    let occupied = Set(missingSpaces(in: edit ?? file.configuration))
    let spaces = running.spaces.filter {
      occupied.contains($0.id) && resolved[SpaceID(rawValue: $0.id)] == nil
    }
    return spaces.isEmpty ? nil : StrandedSpaces(spaces: spaces, file: file)
  }

  /// Spaces still holding saved windows that `config` does not list.
  public func missingSpaces(in config: Configuration) -> [UInt64] {
    let listed = Set(config.spaces.map(\.id))
    return spaces.filter { !$0.windows.isEmpty && !listed.contains($0.id) }.map(\.id)
  }

  /// Emergency restore while Ballast manages nothing: shows every hidden window `client` can
  /// reach at its restore frame and drops its record. No window joins a Space and Space
  /// membership and order stay as they are. A record whose process is not the one that hid
  /// it (`started`), or whose window did not verifiably come back, is kept. Returns the
  /// windows restored.
  public mutating func restoreHidden(
    screens: [ScreenArea], started: (Int32) -> Double?, client: some ConcealClient
  ) -> [WindowKey] {
    var concealer = Concealer()
    var restored: [WindowKey] = []
    hidden.removeAll { record in
      guard started(record.window.pid) == record.window.started else { return false }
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
    let moved = spaces.remove(at: i)
    if let d = spaces.firstIndex(where: { $0.id == destination }) {
      spaces[d].windows += moved.windows
      spaces[d].floating += moved.floating
      spaces[d].tiled += moved.tiled
    } else {
      spaces.append(
        SavedSpace(
          id: destination, windows: moved.windows, floating: moved.floating, tiled: moved.tiled))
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
  private var placement: [WindowKey: (space: SpaceID, rank: Int)]
  /// Saved float state per window; absent when the state did not record one.
  private var floats: [WindowKey: Bool]
  /// Each placed window's saved key; its rank follows `placement`, so moves keep it in order.
  private var placed: [WindowID: WindowKey] = [:]
  /// Failed takeovers so far and when the next try is due, per unresolved record.
  private var schedule: [WindowKey: (failures: Int, due: Double)] = [:]
  /// The parts not matched yet; carried into every save until matched or gone.
  public private(set) var leftover: RecoveryState

  public init(_ state: RecoveryState = RecoveryState()) {
    leftover = state
    // One record per window: the first, which holds the frame from before the first hide.
    var seen = Set<WindowKey>()
    leftover.hidden.removeAll { !seen.insert($0.window).inserted }
    var placement: [WindowKey: (space: SpaceID, rank: Int)] = [:]
    var floats: [WindowKey: Bool] = [:]
    for space in state.spaces {
      for (rank, key) in space.windows.enumerated() {
        placement[key] = (SpaceID(rawValue: space.id), rank)
      }
      for key in space.floating { floats[key] = true }
      for key in space.tiled { floats[key] = false }
    }
    self.placement = placement
    self.floats = floats
  }

  /// The Space shown when the state was saved.
  public var shown: SpaceID? { leftover.shown.map(SpaceID.init(rawValue:)) }

  /// Windows that are back (`live`) but whose earlier-session hide is not taken over yet, so
  /// they may still be off screen. Reads only what is recorded.
  public func pending(live: (WindowKey) -> Bool) -> [WindowID] {
    leftover.hidden.filter { live($0.window) }.map(\.window.id)
  }

  /// Puts a newly seen window back in its saved Space, ahead of windows adopted since and
  /// behind the saved windows that preceded it, floating or tiled as saved. A window that
  /// cannot be resized always floats. With no saved float state (an older file) it takes
  /// `fallback`, its adoption rule's float decision; the rule's Space is never applied.
  /// Only this window moves. False for a window the state does not know.
  public mutating func place(
    _ window: WindowID, key: WindowKey, floating fallback: Bool = false, resizable: Bool = true,
    in model: inout SpaceModel
  ) -> Bool {
    let floating = !resizable || (floats[key] ?? fallback)
    guard let (space, rank) = placement[key], model.space(space) != nil,
      model.adopt(window, into: space, floating: floating)
    else { return false }
    let ahead = model.space(space)!.windows.filter {
      placed[$0].flatMap { placement[$0] }.map { $0.rank < rank } ?? false
    }
    model.reorder(window, to: ahead.count)
    placed[window] = key
    for i in leftover.spaces.indices { leftover.spaces[i].forget { $0 == key } }
    return true
  }

  /// A removed Space's unmatched windows come back at the end of `destination` instead.
  public mutating func moveSpace(_ id: SpaceID, into destination: SpaceID) {
    let base = (placement.values.filter { $0.space == destination }.map(\.rank).max() ?? -1) + 1
    for (key, spot) in placement where spot.space == id {
      placement[key] = (destination, base + spot.rank)
    }
    leftover.moveSpace(id.rawValue, into: destination.rawValue)
  }

  /// Seconds before the next takeover try after `failures` failed ones: 4, doubling to 64.
  public static func retryDelay(after failures: Int) -> Double {
    Double(1 << min(failures + 1, 6))
  }

  /// Takes over the hides left for windows that are live again (`live`: listed by the same
  /// process, by start time, with the same number) and due at `now`, or every live one with
  /// `force`. Space membership and order are left alone. Returns the windows taken over: true
  /// for one still hidden, now held by `concealer` alone; false for one verifiably on a screen.
  /// A rejected window backs off alone. Only a timeout delays its owner's other records.
  /// Skipping an owner still cooling down in `OwnerGate` does not count as a failure.
  public mutating func retry(
    live: (WindowKey) -> Bool, now: Double, force: Bool = false, concealer: inout Concealer,
    screens: [ScreenArea], client: some ConcealClient
  ) -> [WindowID: Bool] {
    var taken: [WindowID: Bool] = [:]
    var stalled: [Int32: Double] = [:]
    var kept: [RecoveryRecord] = []
    for record in leftover.hidden {
      let key = record.window
      guard live(key) else {
        kept.append(record)
        continue
      }
      if let due = stalled[key.pid] {
        schedule[key] = (schedule[key]?.failures ?? 0, max(due, schedule[key]?.due ?? due))
        kept.append(record)
        continue
      }
      guard force || (schedule[key]?.due ?? now) <= now, client.isAvailable(key.pid) else {
        kept.append(record)
        continue
      }
      let result = concealer.adopt(record, screens: screens, client: client)
      // A reveal that failed after adopting leaves the window with the concealer.
      if case .failure(let error) = result, concealer.concealed[key.id] == nil {
        let failures = (schedule[key]?.failures ?? 0) + 1
        let due = now + Self.retryDelay(after: failures)
        schedule[key] = (failures, due)
        if error == .frame(.unresponsive) { stalled[key.pid] = due }
        kept.append(record)
        continue
      }
      taken[key.id] = (try? result.get()) ?? true
      schedule[key] = nil
    }
    leftover.hidden = kept
    return taken
  }

  /// Show All and quit: takes over every live hide left here, then reveals every window
  /// `concealer` holds. One Ballast minimized stays when `unminimizable` says no (its app is
  /// hidden, and showing it would unhide the app). Returns the windows still hidden, sorted,
  /// including every record not taken over; those stay recorded for the next try or session.
  public mutating func revealAll(
    live: (WindowKey) -> Bool, now: Double, concealer: inout Concealer,
    unminimizable: (WindowID) -> Bool, screens: [ScreenArea], client: some ConcealClient
  ) -> [WindowID] {
    _ = retry(
      live: live, now: now, force: true, concealer: &concealer, screens: screens, client: client)
    var kept = leftover.hidden.map(\.window.id)
    for (id, record) in concealer.concealed {
      if record.method == .minimized, !unminimizable(id) {
        kept.append(id)
      } else if case .failure = concealer.reveal(id, screens: screens, client: client) {
        kept.append(id)
      }
    }
    return kept.sorted { ($0.pid, $0.number) < ($1.pid, $1.number) }
  }

  /// Drops leftovers whose window verifiably no longer exists: its process ended, its pid now
  /// belongs to another process, or the window server no longer has it. `alive` is `nil` when
  /// the window server could not be read; nothing is verified then, so nothing is dropped.
  public mutating func prune(started: (Int32) -> Double?, alive: Set<WindowID>?) {
    guard let alive else { return }
    func gone(_ key: WindowKey) -> Bool {
      started(key.pid) != key.started || !alive.contains(key.id)
    }
    leftover.hidden.removeAll { gone($0.window) }
    for i in leftover.spaces.indices { leftover.spaces[i].forget(where: gone) }
    schedule = schedule.filter { !gone($0.key) }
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

  /// Hands each removed Space's saved windows to its destination, for the next session.
  public func moveSpaces(_ destinations: [SpaceID: SpaceID]) throws {
    guard !destinations.isEmpty else { return }
    var state = try load()
    state.moveSpaces(destinations)
    try save(state)
  }
}

extension Concealer {
  /// Takes over a hide an earlier session recorded. True: the window is still hidden (parked
  /// off every screen, or minimized) and now recorded here. False: it is verifiably reachable,
  /// put back if needed, and nothing is recorded. On failure the caller keeps the record.
  public mutating func adopt(
    _ record: RecoveryRecord, screens: [ScreenArea], client: some ConcealClient
  ) -> Result<Bool, ConcealError> {
    let window = record.window.id
    let minimized: Bool
    let frame: CGRect
    switch client.isMinimized(window).flatMap({ m in client.frame(of: window).map { (m, $0) } }) {
    case .failure(let error): return .failure(.frame(error))
    case .success(let state): (minimized, frame) = state
    }
    if minimized {
      // A pending move is not proof that Ballast minimized the window.
      let method: Concealment.Method = record.minimized ? .minimized : .parked(frame)
      insert(window, Concealment(method: method, restore: record.restore))
      return .success(true)
    }
    if Self.isParked(frame, on: screens) {
      insert(window, Concealment(method: .parked(frame), restore: record.restore))
      return .success(true)
    }
    if Self.isReachable(frame, on: screens) { return .success(false) }
    insert(window, Concealment(method: .parked(frame), restore: record.restore))
    return reveal(window, screens: screens, client: client).map { false }
  }
}
