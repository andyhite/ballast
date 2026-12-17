import Foundation

/// One observed application. A bar is the AXTabGroup element itself, not its title, hash or
/// identifier string. Only windows that have individually hosted that element are members.
public struct NativeTabGroups<Bar: Hashable> {
  public struct Group {
    public let id = UUID()
    public fileprivate(set) var active: WindowID?
    fileprivate(set) var unconfirmed: WindowID?
    fileprivate var lastHost: WindowID?
    fileprivate var lifetimes: [WindowID: UUID] = [:]

    public var members: Set<WindowID> { Set(lifetimes.keys) }

    var standalone: WindowID? { lifetimes.count == 1 ? unconfirmed : nil }

    func contains(_ window: WindowID) -> Bool { lifetimes[window] != nil }
  }

  private let pid: Int32
  private var groups: [Bar: Group] = [:]

  public init(pid: Int32) { self.pid = pid }

  /// Nil means to handle this window independently. A known group can lack a current target.
  public func group(of window: WindowID) -> Group? {
    groups.values.first { $0.lifetimes[window] != nil }
  }

  func group(id: UUID) -> Group? { groups.values.first { $0.id == id } }

  func canAct(on host: WindowID, in id: UUID, owns: (WindowID, Bar) -> Bool) -> Bool {
    guard let (bar, group) = groups.first(where: { $0.value.id == id }) else { return false }
    // A bar can still have tabs that have never been selected and have no tracked lifetime.
    return (group.active == host || group.standalone == host) && owns(host, bar)
  }

  mutating func releaseSurvivors(
    confirmedBarless: (WindowID) -> Bool, release: (WindowID) -> Void
  ) {
    for (bar, group) in groups {
      guard let survivor = group.standalone, confirmedBarless(survivor) else { continue }
      groups[bar] = nil
      release(survivor)
    }
  }

  /// Only a sole, listed survivor can attempt a restore, still subject to `canAct`.
  mutating func survivorsForPause(
    _ id: UUID, alive: Set<WindowID>, listed: [WindowID], sameLifetime: (WindowID) -> Bool
  ) -> Group? {
    guard let (bar, group) = groups.first(where: { $0.value.id == id }) else { return nil }
    var remaining = group
    remaining.lifetimes = group.lifetimes.filter { window, _ in
      listed.contains(window) ? sameLifetime(window) : alive.contains(window)
    }
    guard !remaining.lifetimes.isEmpty else { return nil }
    remaining.active = nil
    remaining.unconfirmed = listed.first { remaining.lifetimes[$0] != nil }
    groups[bar] = remaining
    return remaining
  }

  /// Use the same listing just reconciled by the tracker. A nil listing leaves its last
  /// `listed` set intact, but that set cannot tell us which tab is actionable now.
  public mutating func reconcile(
    listed: [WindowID]?, tracker: WindowTracker, listing: WindowListing = .complete,
    bar: (WindowID) -> Bar?
  ) {
    var hosts: [Bar: WindowID] = [:]
    var ambiguous: Set<Bar> = []
    var bars: [WindowID: Bar] = [:]
    // Read each host once, even if AX repeats it while the selected tab is changing.
    let present = Set(listed ?? [])
    for window in present where window.pid == pid && window.number > 0 {
      guard tracker.listed.contains(window), let token = bar(window) else { continue }
      bars[window] = token
      if hosts.updateValue(window, forKey: token) != nil {
        ambiguous.insert(token)
      }
    }
    for token in ambiguous { hosts[token] = nil }

    for token in groups.keys {
      guard let members = groups[token]?.lifetimes else { continue }
      // Direct evidence for another window says nothing about this bar's selection.
      if listing == .failed, hosts[token] == nil,
        members.allSatisfy({ window, lifetime in
          bars[window] == nil && tracker.name(of: window)?.lifetime == lifetime
        })
      {
        continue
      }
      groups[token]?.active = nil
      // If the final two tabs split and both lose the bar, keep the last host in its slot.
      // A lone listed member with unlisted siblings is still only a candidate.
      var unconfirmed: WindowID?
      if hosts[token] == nil, !ambiguous.contains(token) {
        for (window, lifetime) in members
        where present.contains(window) && bars[window] == nil
          && tracker.name(of: window)?.lifetime == lifetime
        {
          if window == groups[token]?.lastHost {
            unconfirmed = window
            break
          }
          if window.number < (unconfirmed?.number ?? .max) { unconfirmed = window }
        }
      }
      groups[token]?.unconfirmed = unconfirmed
      for (window, lifetime) in members {
        let listedElsewhere =
          present.contains(window) && bars[window] != token && unconfirmed != window
        if listedElsewhere || tracker.name(of: window)?.lifetime != lifetime {
          groups[token]?.lifetimes[window] = nil
        }
      }
      // A new host can prove continuity as the previous one detaches or ages out.
      // Reusing the last member's number and bar is not continuity.
      if groups[token]?.lifetimes.isEmpty == true,
        hosts[token].map({ members[$0] != nil }) ?? true
      {
        groups[token] = nil
      }
    }
    for (token, window) in hosts {
      groups[token, default: Group()].active = window
      groups[token]?.lastHost = window
      groups[token]?.lifetimes[window] = tracker.name(of: window)?.lifetime
    }
  }
}
