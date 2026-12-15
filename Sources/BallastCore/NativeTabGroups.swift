import Foundation

/// One observed application. A bar is the AXTabGroup element itself, not its title, hash or
/// identifier string. Only windows that have individually hosted that element are members.
public struct NativeTabGroups<Bar: Hashable> {
  public struct Group {
    public let id = UUID()
    public fileprivate(set) var active: WindowID?
    fileprivate(set) var unconfirmed: WindowID?
    fileprivate var lifetimes: [WindowID: UUID] = [:]

    public var members: Set<WindowID> { Set(lifetimes.keys) }

    var standalone: WindowID? { lifetimes.count == 1 ? unconfirmed : nil }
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
    listed: [WindowID]?, tracker: WindowTracker, bar: (WindowID) -> Bar?
  ) {
    var hosts: [Bar: WindowID] = [:]
    var ambiguous: Set<Bar> = []
    var withBar: Set<WindowID> = []
    // Read each host once, even if AX repeats it while the selected tab is changing.
    let present = Set(listed ?? [])
    for window in present where window.pid == pid && window.number > 0 {
      guard tracker.listed.contains(window), let token = bar(window) else { continue }
      withBar.insert(window)
      if hosts.updateValue(window, forKey: token) != nil {
        ambiguous.insert(token)
      }
    }
    for token in ambiguous {
      hosts[token] = nil
      groups[token] = nil
    }

    for token in groups.keys {
      groups[token]?.active = nil
      guard let members = groups[token]?.lifetimes else { continue }
      // A missed bar read is not a detach. Reserve only a lone, previously proven host.
      var unconfirmed: WindowID?
      if hosts[token] == nil, let candidate = members.keys.first(where: present.contains),
        !withBar.contains(candidate), tracker.name(of: candidate)?.lifetime == members[candidate],
        !members.keys.contains(where: { $0 != candidate && present.contains($0) })
      {
        unconfirmed = candidate
      }
      groups[token]?.unconfirmed = unconfirmed
      for (window, lifetime) in members {
        let listedElsewhere =
          present.contains(window) && hosts[token] != window && unconfirmed != window
        if listedElsewhere || tracker.name(of: window)?.lifetime != lifetime {
          groups[token]?.lifetimes[window] = nil
        }
      }
      // A listing gap can age out the old host in the very pass that proves the next.
      if groups[token]?.lifetimes.isEmpty == true,
        hosts[token] == nil || members.keys.contains(where: present.contains)
      {
        groups[token] = nil
      }
    }
    for (token, window) in hosts {
      groups[token, default: Group()].active = window
      groups[token]?.lifetimes[window] = tracker.name(of: window)?.lifetime
    }
  }
}
