import Foundation

/// What Accessibility reports for one window, reduced to what management decisions need.
public struct WindowCandidate: Equatable, Sendable {
  public let id: WindowID
  public let role: String?
  public let subrole: String?

  public init(id: WindowID, role: String?, subrole: String?) {
    self.id = id
    self.role = role
    self.subrole = subrole
  }
}

/// Decides which windows Ballast manages. Titles and geometry play no part.
public enum WindowClassifier {
  /// Standard windows and floating panels are managed. Dialogs attach to their Space;
  /// sheets, system windows and Ballast's own windows are left alone.
  /// Launchers and agent apps are excluded earlier: Ballast observes only regular (Dock) apps.
  public static func isManageable(_ window: WindowCandidate, ownPID: Int32) -> Bool {
    let decision = classify(window, ownPID: ownPID)
    return decision == .standard || decision == .floating
  }

  package enum Decision {
    case standard, floating, attached, unresolved, excluded

    var tracked: Bool { self != .unresolved && self != .excluded }
  }

  package static func decision(for subrole: String?) -> Decision {
    switch subrole {
    case "AXStandardWindow": .standard
    case "AXFloatingWindow": .floating
    case "AXDialog": .attached
    case nil, "AXUnknown": .unresolved
    default: .excluded
    }
  }

  package static func classify(_ window: WindowCandidate, ownPID: Int32) -> Decision {
    if window.id.pid == ownPID { return .excluded }
    // AXUnknown can precede the real type. A definite exclusion still wins over an unknown.
    if let role = window.role, role != "AXWindow", role != "AXUnknown" { return .excluded }
    let type = decision(for: window.subrole)
    return window.role == "AXWindow" || type == .excluded ? type : .unresolved
  }
}

/// A failed AXWindows read supplies only direct evidence. Partial lists lack some metadata.
public enum WindowListing {
  case failed, partial, complete
}

/// A creation or focus event can precede AXWindows, and a later listing can omit it again.
package struct WindowDiscovery<Element: Hashable> {
  private struct Reference {
    let element: Element
    var id: WindowID?
    var missedNumber = false
  }

  private enum Observation {
    case missingNumber
    case identified(WindowID, WindowClassifier.Decision)
  }

  private var references: [Reference] = []
  private var resolved: [Element: Observation] = [:]
  private var listedElements: Set<Element> = []
  private var bars: [WindowID: Element] = [:]
  private var nonTabControls: [WindowID: [Element]] = [:]
  private var barHosts: [WindowID: Element]?
  private var idlePolls = 0

  package mutating func invalidateBars() {
    barHosts = nil
    bars = [:]
    nonTabControls = [:]
    idlePolls = 0
  }

  package mutating func tabBars(
    for windows: [WindowID: Element], elements: (Element, String) -> [Element]?,
    string: (Element, String) -> String?, belongs: (Element, Element) -> Bool
  ) -> [WindowID: Element] {
    if barHosts != windows {
      invalidateBars()
      barHosts = windows
    }
    // A bar can appear or disappear without a notification or a change to AXWindows.
    for (id, window) in windows {
      let cached = bars[id]
      let bar = NativeTabBar.find(
        in: window, cachedBar: cached, skipping: nonTabControls[id],
        updateNonTabs: { nonTabControls[id] = $0 }, elements: elements, string: string,
        belongs: { belongs($0, window) })
      if bar != cached { bars[id] = bar }
    }
    return bars
  }

  /// Only a fully classified child list on an actual AXWindows entry proves absence.
  package func confirmedBarless(_ id: WindowID) -> Bool {
    guard listing == .complete, let window = barHosts?[id] else { return false }
    return listedElements.contains(window) && nonTabControls[id] != nil
  }

  /// Reuse the last classification only while the same window still has the same controls.
  package func unchangedStandalone(
    _ host: WindowID, element: Element, routes: NativeTabRouting<Element>,
    children: () -> [Element]?
  ) -> Bool {
    guard !awaiting, !ambiguous.contains(host), barHosts?[host] == element,
      routes.tile(for: host) == host, !routes.isGrouped(host),
      routes.name(of: host)?.target == host,
      confirmedBarless(host), let cached = nonTabControls[host]
    else { return false }
    return children() == cached
  }

  /// Numbers that more than one listed element claimed; they never prove a standalone host.
  private var ambiguous: Set<WindowID> = []

  package private(set) var listing: WindowListing = .failed
  /// Direct evidence can precede both AX metadata and on-screen confirmation.
  package private(set) var awaiting = false

  package init() {}

  package func remembers(_ element: Element, as id: WindowID) -> Bool {
    references.contains { $0.element == element && $0.id == id && !$0.missedNumber }
  }

  package mutating func forget(_ closed: [WindowID]) {
    guard !closed.isEmpty else { return }
    references.removeAll { reference in
      guard let id = reference.id else { return false }
      return closed.contains(id)
    }
  }

  /// A stalled owner can send creations even while the gate skips all its reads.
  package mutating func remember(_ element: Element) {
    guard !references.contains(where: { $0.element == element }) else { return }
    let pendingLimit = 16
    if references.count >= pendingLimit, references.count(where: { $0.id == nil }) >= pendingLimit,
      let oldest = references.firstIndex(where: { $0.id == nil })
    {
      references.remove(at: oldest)
    }
    references.append(Reference(element: element))
  }

  package mutating func windows(
    listed: [Element]?, direct: Element?, ownPID: Int32, isPoll: Bool = true,
    known: [WindowID: Element] = [:], standalone: (WindowID) -> Bool = { _ in false },
    identify: (Element) -> WindowID?, candidate: (WindowID, Element) -> WindowCandidate,
    confirmed: (WindowID, Element) -> Bool
  ) -> [(WindowID, Element)] {
    listing = listed == nil ? .failed : .complete
    awaiting = false
    let elements = Set(listed ?? [])
    ambiguous = []
    if isPoll { idlePolls += 1 }
    if idlePolls >= 4 {
      bars = [:]
      idlePolls = 0
    }
    if elements != listedElements {
      invalidateBars()
      // A window first found by polling may never have sent a creation or focus event.
      // Recheck its exact identity and visibility during gaps, just like a direct arrival.
      for (element, observation) in resolved where !elements.contains(element) {
        guard case .identified(let id, _) = observation, known[id] == element,
          standalone(id), !references.contains(where: { $0.element == element })
        else { continue }
        references.append(Reference(element: element, id: id))
      }
      listedElements = elements
      resolved = resolved.filter { elements.contains($0.key) }
    }
    if let direct { remember(direct) }
    func observe(_ element: Element, inList: Bool) -> Observation {
      let window = identify(element).map { candidate($0, element) }
      // A remembered element can lose its metadata after close without weakening AXWindows.
      if inList,
        window?.role == nil || window?.subrole == nil
          || window?.role == "AXUnknown" || window?.subrole == "AXUnknown"
      {
        listing = .partial
      }
      guard let window else { return .missingNumber }
      return .identified(window.id, WindowClassifier.classify(window, ownPID: ownPID))
    }

    var result: [(WindowID, Element)] = []
    var observations: [Element: Observation] = [:]
    var claimed: [WindowID: Element] = [:]
    for element in listed ?? [] {
      guard observations[element] == nil else { continue }
      let observation: Observation
      if case .identified(let id, let decision) = resolved[element], known[id] == element {
        observation = .identified(id, decision)
      } else {
        observation = observe(element, inList: true)
        if case .identified(_, let decision) = observation, decision.tracked {
          resolved[element] = observation
        } else {
          resolved[element] = nil
        }
      }
      if !references.isEmpty { observations[element] = observation }
      if case .identified(let id, let decision) = observation {
        if let owner = claimed.updateValue(element, forKey: id), owner != element {
          ambiguous.insert(id)
        }
        if decision.tracked { result.append((id, element)) }
      }
    }

    guard !references.isEmpty else { return result }
    // A listing (even a panel) wins, then the newest event for a reused number.
    let listedCount = result.count
    for index in references.indices.reversed() {
      let reference = references[index]
      let element = reference.element
      let listing = observations[element]
      if let id = reference.id, let owner = claimed[id], owner != element {
        references.remove(at: index)
        continue
      }
      switch listing ?? observe(element, inList: false) {
      case .missingNumber:
        // A burst of notifications must not exhaust the retry before the next complete poll.
        if reference.missedNumber && isPoll {
          references.remove(at: index)
        } else {
          references[index].missedNumber = true
          awaiting = true
        }
      case .identified(let id, let decision):
        if claimed[id] == nil { claimed[id] = element }
        guard claimed[id] == element, decision != .excluded,
          reference.id == nil || reference.id == id
        else {
          references.remove(at: index)
          continue
        }
        if reference.id == nil || reference.missedNumber {
          references[index] = Reference(element: element, id: id)
        }
        if decision == .unresolved {
          awaiting = true
        } else if listing == nil {
          if confirmed(id, element) {
            result.append((id, element))
          } else if known[id] != element {
            awaiting = true
          }
        }
      }
    }
    result[listedCount...].reverse()
    return result
  }
}

/// Changes to tracked windows and their availability to the layout in one reconcile.
public struct WindowDelta: Equatable, Sendable {
  public var added: [WindowID] = []
  public var removed: [WindowID] = []
  /// A removed tile whose live host was proven to belong to another tile.
  var joined: [WindowID: WindowID] = [:]
  /// Existing tiles whose selected tab was first seen on their bar.
  var newTabHosts: [WindowID] = []
  /// The destination tile of a detached host (new or existing) and its source tile.
  package var detached: [WindowID: WindowID] = [:]
  /// A first tab inherits placement before app rules, unlike a proven detach.
  var firstTab: WindowID?
  /// A new AX element took a tracked number without closing its slot in the Space.
  public internal(set) var replaced: Set<WindowID> = []
  /// The listed elements changed, even if their window numbers stayed the same.
  public internal(set) var listingChanged = false
  /// A standalone window is actionable again after a switch may have skipped it.
  var relisted = false

  public init(added: [WindowID] = [], removed: [WindowID] = []) {
    self.added = added
    self.removed = removed
  }

  public var isEmpty: Bool {
    added.isEmpty && removed.isEmpty && newTabHosts.isEmpty && detached.isEmpty && !listingChanged
  }
}

/// A snapshot for the rename field. A recycled window number must reject an old editor's save.
public struct WindowName: Equatable, Sendable {
  public let window: WindowID
  package let lifetime = UUID()
  /// The physical window to preview. A native group can temporarily have no selected host.
  public internal(set) var target: WindowID?
  public private(set) var nickname: String?

  init(window: WindowID) {
    self.window = window
    target = window
  }

  package func canRename(from original: WindowName) -> Bool {
    window == original.window && lifetime == original.lifetime && nickname == original.nickname
  }

  mutating func rename(_ original: WindowName, to input: String?) -> Bool {
    guard let input, canRename(from: original) else { return false }
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let updated = trimmed.isEmpty ? nil : trimmed
    guard nickname != updated else { return false }
    nickname = updated
    return true
  }
}

/// The lifetime and availability checks shared by Overview and Space drops.
public protocol WindowTracking {
  func name(of window: WindowID) -> WindowName?
  func isPresent(_ window: WindowID) -> Bool
}

/// Tracks live window identities across missed, duplicated and transient notifications.
///
/// A missing AX entry alone never proves closure. WindowServer can retain a closed
/// window, but ordering it out is distinct from switching to another macOS Space.
public struct WindowTracker: WindowTracking, Equatable, Sendable {
  public static let closureMisses = 2
  package static let unlistedTimeout: TimeInterval = 5 * 60

  private struct Tracked: Equatable, Sendable {
    var name: WindowName
    var misses = 0
    var unlistedSince: TimeInterval?
  }

  private var tracked: [WindowID: Tracked] = [:]
  /// Tracked windows the app's Accessibility list currently includes.
  public private(set) var listed: Set<WindowID> = []

  public init() {}

  public var windows: Set<WindowID> { Set(tracked.keys) }

  public func name(of window: WindowID) -> WindowName? { tracked[window]?.name }

  public func isPresent(_ window: WindowID) -> Bool { listed.contains(window) }

  /// A regular app can report -1 even when WindowServer knows its process. Match the
  /// running application itself, not a name or bundle ID shared with other processes.
  public static func ownerPID(
    reported: Int32, windows: Set<WindowID>?, matches: (Int32) -> Bool
  ) -> Int32? {
    if reported > 0 { return reported }
    guard let windows else { return nil }
    var checked: Set<Int32> = []
    for window in windows where window.pid > 0 && checked.insert(window.pid).inserted {
      if matches(window.pid) { return window.pid }
    }
    return nil
  }

  /// Reconciles one app's windows.
  /// - Parameters:
  ///   - listed: the manageable windows the app's Accessibility list returned, in order; `nil`
  ///     when the app did not answer, which never counts against its windows.
  ///   - alive: every window the window server still has, any app; `nil` when it could not
  ///     be read, which never counts against a window.
  ///   - replaced: a different AX element now owns a number before the old one aged out.
  ///   - afterPause: a fresh listing and WindowServer snapshot together confirm closures
  ///     immediately; there were no intervening notification passes to count.
  ///   - now: monotonic seconds, independent of notification frequency.
  ///   - orderedOut: true only for an unprotected window confirmed ordered out by WindowServer.
  @discardableResult
  public mutating func reconcile(
    pid: Int32, listed entries: [WindowID]?, alive: Set<WindowID>?, replaced: Set<WindowID> = [],
    afterPause: Bool = false, listing: WindowListing = .complete,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime,
    orderedOut: (WindowID) -> Bool = { _ in false }
  ) -> WindowDelta {
    guard let entries else { return WindowDelta() }
    var delta = WindowDelta()
    for window in entries {
      if listed.insert(window).inserted { delta.listingChanged = true }
      if tracked[window] == nil {
        delta.added.append(window)
      } else if replaced.contains(window), delta.replaced.insert(window).inserted {
        delta.listingChanged = true
      } else {
        tracked[window]?.misses = 0
        tracked[window]?.unlistedSince = nil
        continue
      }
      tracked[window] = Tracked(name: WindowName(window: window))
    }
    guard listing != .failed else { return delta }
    let present = Set(entries)
    for window in tracked.keys.sorted(by: order)
    where window.pid == pid && !present.contains(window) {
      if listed.remove(window) != nil { delta.listingChanged = true }
      let live = alive?.contains(window)
      let missed = live == false ? (tracked[window]?.misses ?? 0) + 1 : 0
      let since =
        listing == .complete && live == true && orderedOut(window)
        ? tracked[window]?.unlistedSince ?? now : nil
      if missed >= (afterPause ? 1 : Self.closureMisses)
        || now - (since ?? now) >= Self.unlistedTimeout
      {
        tracked[window] = nil
        delta.removed.append(window)
      } else {
        tracked[window]?.misses = missed
        tracked[window]?.unlistedSince = since
      }
    }
    return delta
  }

  private func order(_ a: WindowID, _ b: WindowID) -> Bool {
    (a.pid, a.number) < (b.pid, b.number)
  }
}

/// Coalesce reflows after a minimize, restore, interrupted write or newly learned minimum.
/// Some apps keep minimized windows in their Accessibility list, so only their state tells.
public struct MinimizeReflow: Equatable, Sendable {
  /// The windows each shown Space's last arrangement included.
  private(set) var arranged: [SpaceID: Set<WindowID>] = [:]
  private var omitted: [SpaceID: Set<WindowID>] = [:]
  /// Spaces waiting for the one scheduled reflow.
  public private(set) var pending: Set<SpaceID> = []
  // Keep every attempted owner's windows, even when a later pass reads none of them.
  private var retried: [SpaceID: Set<WindowID>] = [:]
  private var correcting: Set<SpaceID> = []

  package var retrying: Set<WindowID> {
    pending.reduce(into: []) { windows, space in
      if let attempted = retried[space] { windows.formUnion(attempted) }
    }
  }

  public init() {}

  /// Call after every arrangement of `space` with the windows it included.
  public mutating func arranged(
    _ space: SpaceID, _ windows: [WindowID], unresponsive: Set<WindowID> = []
  ) {
    if correcting.remove(space) == nil { retried[space] = nil }
    arranged[space] = Set(windows)
    omitted[space] = unresponsive.isEmpty ? nil : unresponsive
  }

  mutating func forget(_ space: SpaceID) {
    arranged[space] = nil
    omitted[space] = nil
    pending.remove(space)
    retried[space] = nil
    correcting.remove(space)
  }

  mutating func forget(_ window: WindowID, in space: SpaceID) {
    retried[space]?.remove(window)
    omitted[space]?.remove(window)
    if omitted[space]?.isEmpty == true { omitted[space] = nil }
  }

  mutating func interrupted(_ window: WindowID, in space: SpaceID, unresponsive: Bool) -> Bool {
    if unresponsive {
      // A first attempt can stall after a sibling has queued an owner-wide correction.
      retried[space]?.remove(window)
      omitted[space, default: []].insert(window)
      return false
    }
    markRetry(window, in: space)
    // Interruptions on the same tick can arrive in either order. Wait for a fresh listing.
    if let waiting = omitted[space] { retried[space]?.subtract(waiting) }
    return enqueue(space)
  }

  // Cooldown covers the owner: a sibling already at its tile can fail the next read too.
  private mutating func markRetry(_ window: WindowID, in space: SpaceID) {
    guard retried[space, default: []].insert(window).inserted else { return }
    for sibling in arranged[space] ?? [] where sibling.pid == window.pid {
      retried[space]?.insert(sibling)
    }
    for sibling in omitted[space] ?? [] where sibling.pid == window.pid {
      retried[space]?.insert(sibling)
    }
  }

  /// A failed list can still have remembered direct windows. Only a fresh answer counts.
  package mutating func recover(
    from listing: WindowListing, listed: some Collection<WindowID>,
    shown: some Sequence<SpaceID>, settling: Bool
  ) -> Bool {
    guard !settling, !omitted.isEmpty, listing != .failed else { return false }
    let idle = pending.isEmpty
    for space in shown {
      guard let windows = omitted[space] else { continue }
      let recovered = windows.intersection(listed)
      guard !recovered.isEmpty else { continue }
      for window in recovered { markRetry(window, in: space) }
      if let attempted = retried[space] { omitted[space]?.subtract(attempted) }
      if omitted[space]?.isEmpty == true { omitted[space] = nil }
      pending.insert(space)
    }
    return idle && !pending.isEmpty
  }

  package func included(_ window: WindowID, in space: SpaceID) -> Bool {
    arranged[space]?.contains(window) == true
  }

  /// Notes a minimize or restore of `window`. `eligible`: it can take part in the layout now
  /// (not minimized, fullscreen or in a hidden app). A shown Space needs a reflow when that
  /// differs from its last arrangement; a hidden Space when the window is back on screen, to
  /// hide it again. Nothing is asked while displays settle: the placement pass that follows
  /// arranges every shown Space and hides the rest. True when a reflow must be scheduled.
  public mutating func note(
    _ window: WindowID, in space: SpaceID, eligible: Bool, shown: Bool, settling: Bool
  ) -> Bool {
    guard !settling else { return false }
    let changed = shown ? included(window, in: space) != eligible : eligible
    guard changed else { return false }
    retried[space] = nil
    return enqueue(space)
  }

  mutating func enqueue(_ space: SpaceID) -> Bool {
    defer { pending.insert(space) }
    return pending.isEmpty
  }

  /// The Spaces the scheduled reflow arranges; none when displays began settling since.
  public mutating func take(settling: Bool) -> Set<SpaceID> {
    correcting = settling ? [] : pending
    pending = []
    return correcting
  }

  /// A hidden Space or a refused placement may never reach `arranged`.
  package mutating func finishReflow() {
    correcting = []
  }
}

extension SpaceModel {
  /// A detached tab joins its source without changing either Space's focus history.
  mutating func adoptDetached(_ window: WindowID, after source: WindowID, floating: Bool) -> Bool {
    guard let space = spaceID(containing: source), adopt(window, into: space, floating: floating)
    else { return false }
    return reorder(window, after: source)
  }

  mutating func followJoin(_ retired: WindowID, to owner: WindowID) {
    if focusTarget == retired, spaceID(containing: owner) == focusedSpace { focus(owner) }
  }
}

extension SpaceSession {
  /// A switch can skip an entire hidden app without changing its window list. Recheck
  /// those windows even if their last arrangement included them before the switch.
  package func needsAppVisibilityCheck(_ window: WindowID) -> Bool {
    if isComparing(window) { return comparison.id != nil }
    guard let space = model.spaceID(containing: window) else { return false }
    return !isShown(space) || !reflows.included(window, in: space)
      || concealer.concealed[window] != nil
      || model.space(space)?.stackGroup(containing: window) != nil
  }
}
