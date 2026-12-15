import Foundation

/// One observed application. A bar is the AXTabGroup element itself, not its title, hash or
/// identifier string. Only windows that have individually hosted that element are members.
public struct NativeTabGroups<Bar: Hashable> {
  public struct Group {
    public let id = UUID()
    public fileprivate(set) var active: WindowID?
    fileprivate var lifetimes: [WindowID: UUID] = [:]

    public var members: Set<WindowID> { Set(lifetimes.keys) }
  }

  private let pid: Int32
  private var groups: [Bar: Group] = [:]

  public init(pid: Int32) { self.pid = pid }

  /// Nil means to handle this window independently. A known group can lack a current target.
  public func group(of window: WindowID) -> Group? {
    groups.values.first { $0.lifetimes[window] != nil }
  }

  func group(id: UUID) -> Group? { groups.values.first { $0.id == id } }

  func bar(for id: UUID) -> Bar? { groups.first { $0.value.id == id }?.key }

  /// Use the same listing just reconciled by the tracker. A nil listing leaves its last
  /// `listed` set intact, but that set cannot tell us which tab is actionable now.
  public mutating func reconcile(
    listed: [WindowID]?, tracker: WindowTracker, bar: (WindowID) -> Bar?
  ) {
    var hosts: [Bar: WindowID] = [:]
    var ambiguous: Set<Bar> = []
    // Read each host once, even if AX repeats it while the selected tab is changing.
    let present = Set(listed ?? [])
    for window in present where window.pid == pid && window.number > 0 {
      guard tracker.listed.contains(window), let token = bar(window) else { continue }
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
      for (window, lifetime) in members {
        let listedElsewhere = present.contains(window) && hosts[token] != window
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
