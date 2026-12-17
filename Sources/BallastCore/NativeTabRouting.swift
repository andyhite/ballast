import CoreGraphics
import Foundation

/// One app's physical AX lifetimes, projected onto the IDs used by Spaces and layouts.
/// The first host lends its number to the tile, but need not stay open or selected.
public struct NativeTabRouting<Bar: Hashable> {
  private struct Tile {
    var name: WindowName
    var group: UUID?
    var last: WindowID
    var title = ""
  }

  public struct Change {
    public fileprivate(set) var delta = WindowDelta()
    public fileprivate(set) var retargeted: [WindowID] = []
    /// Losing or regaining a target alone does not change the physical owner.
    package fileprivate(set) var changedOwners: [WindowID] = []
    public fileprivate(set) var closed: [WindowID] = []
  }

  private let pid: Int32
  private var tracker = WindowTracker()
  private var groups: NativeTabGroups<Bar>
  /// An inferred first-tab source stays independent until it actually hosts the bar.
  private var firstTabGroups: [WindowID: UUID] = [:]
  private var tiles: [WindowID: Tile] = [:]
  private var selected: [WindowID: WindowID] = [:]
  private var nextLocalNumber = -1

  public init(pid: Int32) {
    self.pid = pid
    groups = NativeTabGroups(pid: pid)
  }

  /// Listed tile IDs only, never the last recovery owner during a gap.
  package var listed: Dictionary<WindowID, WindowID>.Values { selected.values }

  public func name(of tile: WindowID) -> WindowName? { tiles[tile]?.name }

  public func title(of tile: WindowID) -> String { tiles[tile]?.title ?? "" }

  @discardableResult
  public mutating func updateTitle(_ title: String, of host: WindowID) -> Bool {
    guard let id = selected[host], tiles[id]?.title != title else { return false }
    tiles[id]?.title = title
    return true
  }

  /// A switch may precede both its notification and the next poll. Recheck the bar's
  /// owner before acting, without guessing a replacement from the focus notification.
  public func target(of tile: WindowID, owns: (WindowID, Bar) -> Bool) -> WindowID? {
    guard let route = tiles[tile], let host = route.name.target else { return nil }
    if let group = route.group, !groups.canAct(on: host, in: group, owns: owns) {
      return nil
    }
    return host
  }

  public func isGrouped(_ tile: WindowID) -> Bool { tiles[tile]?.group != nil }

  /// Only current hosts may deliver focus, geometry or title events to a tile.
  public func tile(for host: WindowID) -> WindowID? { selected[host] }

  /// AX can report the wrong PID. Keep an unknown window, but reject a stale tab selection.
  package static func focusedWindow(
    _ reported: WindowID, in routes: some Sequence<Self>, verifiedTarget: (WindowID) -> WindowID?
  ) -> WindowID? {
    for route in routes {
      let host = WindowID(pid: route.pid, number: reported.number)
      if let tile = route.tile(for: host) {
        return verifiedTarget(tile) == host ? tile : nil
      }
    }
    return reported
  }

  /// A missing AX role drops selection, not ownership of a standalone window's hide.
  package func isParkedStandalone(_ host: WindowID, in concealer: Concealer) -> Bool {
    if let tile = selected[host] {
      return !isGrouped(tile) && concealer.concealed[tile] != nil
    }
    return concealer.concealed.keys.contains { !isGrouped($0) && tiles[$0]?.last == host }
  }

  /// For the recovery file only. A listing gap must not erase a parked window's owner.
  public func recoveryTarget(of tile: WindowID) -> WindowID? { tiles[tile]?.last }

  /// Pause has fresh closure evidence but must not discover or adopt unrelated windows.
  package mutating func closedForPause(
    _ tile: WindowID, alive: Set<WindowID>, listed: [WindowID], sameLifetime: (WindowID) -> Bool
  ) -> Bool {
    guard var route = tiles[tile], !alive.contains(route.last), !listed.contains(route.last)
    else { return false }
    guard let id = route.group,
      let group = groups.survivorsForPause(
        id, alive: alive, listed: listed, sameLifetime: sameLifetime),
      let survivor = group.unconfirmed ?? group.members.min(by: { $0.number < $1.number })
    else { return true }
    selected[route.last] = nil
    route.last = survivor
    route.name.target = group.standalone
    if let host = group.standalone { selected[host] = tile }
    tiles[tile] = route
    return false
  }

  public mutating func rename(_ original: WindowName, to input: String?) -> Bool {
    tiles[original.window]?.name.rename(original, to: input) ?? false
  }

  public mutating func terminate() -> WindowDelta {
    var delta = WindowDelta(removed: tiles.keys.sorted { $0.number < $1.number })
    delta.listingChanged = !tiles.isEmpty
    self = Self(pid: pid)
    return delta
  }

  public mutating func reconcile(
    listed: [WindowID]?, alive: Set<WindowID>?, replaced: Set<WindowID> = [],
    afterPause: Bool = false, listing: WindowListing = .complete,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime,
    orderedOut: (WindowID) -> Bool = { _ in false },
    confirmedBarless: (WindowID) -> Bool = { _ in false }, bar: (WindowID) -> Bar?
  ) -> Change {
    var change = Change()
    if listing == .failed, listed?.isEmpty != false { return change }
    let previousGroups = groups
    let physical = tracker.reconcile(
      pid: pid, listed: listed, alive: alive, replaced: replaced, afterPause: afterPause,
      listing: listing, now: now,
      orderedOut: {
        firstTabGroups[$0] == nil && previousGroups.group(of: $0) == nil && orderedOut($0)
      })
    change.closed = physical.removed
    groups.reconcile(listed: listed, tracker: tracker, listing: listing, bar: bar)
    selected.removeAll(keepingCapacity: true)
    var missing: WindowID?
    var ambiguous = false

    for id in tiles.keys {
      guard var tile = tiles[id] else { continue }
      let group = tile.group.flatMap(groups.group(id:))
      let previous = tile.name.target
      let oldOwner = tile.last
      let wasGrouped = tile.group != nil
      // The last selection can close in the same listing that proves a sibling joined
      // another bar. Resolve that live member before treating the old tile as closed.
      if group == nil, let former = tile.group.flatMap(previousGroups.group(id:)),
        tracker.name(of: tile.last) == nil || replaced.contains(tile.last),
        let survivor = listed?.first(where: { former.contains($0) && !replaced.contains($0) })
      {
        tile.last = survivor
      }
      if let group {
        tile.name.target = group.active ?? group.standalone
        if let host = group.active, physical.added.contains(host) {
          // This host may have a saved placement and hide without ever having its own tile.
          change.delta.newTabHosts.append(id)
        }
        if let candidate = group.unconfirmed {
          tile.last = candidate
        } else if group.active == nil,
          !group.contains(tile.last),
          let survivor = group.members.min(by: { $0.number < $1.number })
        {
          // Retain recovery during a listing gap, without guessing the selected tab.
          tile.last = survivor
        }
      } else if listed != nil, tracker.listed.contains(tile.last) {
        tile.group = groups.group(of: tile.last)?.id
        // A late bar read can identify a window previously tracked independently.
        if let group = tile.group, let owner = tiles.first(where: { $0.value.group == group }) {
          if !replaced.contains(tile.last) { change.delta.joined[id] = owner.key }
          tiles[id] = nil
          change.delta.removed.append(id)
          change.delta.listingChanged = true
          continue
        }
        tile.name.target = tile.last
        if replaced.contains(tile.last) {
          change.delta.replaced.insert(id)
          change.delta.listingChanged = true
          tile.name = WindowName(window: id)
          tile.name.target = tile.last
        }
      } else if tracker.name(of: tile.last) != nil {
        if !wasGrouped, previous != nil, listed != nil {
          if missing != nil { ambiguous = true }
          missing = id
        }
        if wasGrouped || listed != nil { tile.name.target = nil }
      } else {
        tiles[id] = nil
        change.delta.removed.append(id)
        change.delta.listingChanged = true
        continue
      }
      if let host = tile.name.target {
        tile.last = host
        selected[host] = id
      }
      let ownerChanged = oldOwner != tile.last || replaced.contains(tile.last)
      if ownerChanged { change.changedOwners.append(id) }
      if previous != tile.name.target || ownerChanged {
        if wasGrouped || tile.group != nil || replaced.contains(tile.last) {
          change.retargeted.append(id)
        } else {
          change.delta.listingChanged = true
          if previous == nil { change.delta.relisted = true }
        }
      }
      tiles[id] = tile
    }

    var firstTab: WindowID?
    for host in listed ?? [] where selected[host] == nil {
      let group = groups.group(of: host)
      if let group, group.active != host { continue }
      var id = host
      // A former host's number may be reused while its group still owns the tile ID.
      if tiles[id] != nil || change.delta.removed.contains(id) {
        id = WindowID(pid: pid, number: nextLocalNumber)
        nextLocalNumber -= 1
      }
      var name = WindowName(window: id)
      name.target = host
      tiles[id] = Tile(name: name, group: group?.id, last: host)
      selected[host] = id
      if missing != nil, group != nil, physical.added.contains(host) {
        if firstTab != nil { ambiguous = true }
        firstTab = id
      }
      change.delta.added.append(id)
      change.delta.listingChanged = true
    }

    // A tab can leave a still-live group directly for an existing tile. Resolve both
    // ends after routing so recovery doesn't depend on which tile was visited first.
    for id in [change.delta.added, change.retargeted].joined() {
      if let tile = tiles[id], let host = tile.name.target, !replaced.contains(host),
        let former = previousGroups.group(of: host), former.id != tile.group,
        let source = tiles.first(where: { $0.value.group == former.id })?.key
      {
        change.delta.detached[id] = source
      }
    }
    // The listing suggests placement, not shared identity. Only the bar can prove a join.
    if !ambiguous, let missing, let firstTab, change.delta.detached[firstTab] == nil {
      change.delta.firstTab = firstTab
      change.delta.detached[firstTab] = missing
      if let source = tiles[missing]?.last { firstTabGroups[source] = tiles[firstTab]?.group }
    }
    // A simultaneous detach still needs the source group's identity for placement above.
    groups.releaseSurvivors(confirmedBarless: confirmedBarless) { host in
      if let id = selected[host] { tiles[id]?.group = nil }
    }
    for (source, group) in firstTabGroups
    where tracker.listed.contains(source) || tracker.name(of: source) == nil
      || groups.group(id: group) == nil
    {
      firstTabGroups[source] = nil
    }
    return change
  }
}

/// Layout and concealment use tile IDs. Resolve only at the physical client boundary,
/// including readback and rollback; never fall back to the first tab during a gap.
public struct RoutedClient<Base: ConcealClient>: ConcealClient {
  private let base: Base
  private let target: (WindowID) -> WindowID?

  public init(_ base: Base, target: @escaping (WindowID) -> WindowID?) {
    self.base = base
    self.target = target
  }

  public func isAvailable(_ pid: Int32) -> Bool { base.isAvailable(pid) }

  public func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    target(window).map(base.frame(of:)) ?? .failure(.rejected)
  }

  public func setFrame(_ frame: CGRect, current: CGRect, of window: WindowID) -> Result<
    Void, FrameError
  > {
    guard let host = target(window) else { return .failure(.rejected) }
    return base.setFrame(frame, current: current, of: host)
  }

  public func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    target(window).map(base.isMinimized) ?? .failure(.rejected)
  }
}
