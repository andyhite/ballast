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
  /// Only standard document windows of other apps. Sheets, dialogs, floating panels and
  /// Ballast's own windows are left alone. Launchers and agent apps are excluded earlier:
  /// Ballast observes only regular (Dock) apps.
  public static func isManageable(_ window: WindowCandidate, ownPID: Int32) -> Bool {
    classify(window, ownPID: ownPID) == .standard
  }

  package enum Decision {
    case standard, unresolved, excluded
  }

  package static func classify(_ window: WindowCandidate, ownPID: Int32) -> Decision {
    if window.id.pid == ownPID { return .excluded }
    if let role = window.role, role != "AXWindow" { return .excluded }
    if let subrole = window.subrole, subrole != "AXStandardWindow" { return .excluded }
    return window.role == nil || window.subrole == nil ? .unresolved : .standard
  }
}

/// A creation or focus event can precede AXWindows, and a later listing can omit it again.
package struct WindowDiscovery<Element: Equatable> {
  /// Direct references to retry when unlisted, not proof that the window is on screen.
  package private(set) var unlisted: [WindowID: Element] = [:]

  package init() {}

  package mutating func windows(
    listed: [Element], direct: Element?, ownPID: Int32,
    identify: (Element) -> WindowID?, candidate: (WindowID, Element) -> WindowCandidate,
    confirmed: (WindowID, Element) -> Bool
  ) -> [(WindowID, Element)] {
    func manageable(_ id: WindowID, _ element: Element) -> Bool {
      switch WindowClassifier.classify(candidate(id, element), ownPID: ownPID) {
      case .standard: return true
      case .unresolved: return false
      case .excluded:
        unlisted[id] = nil
        return false
      }
    }

    var result: [(WindowID, Element)] = []
    var matched: Set<WindowID> = []
    let announced = direct.flatMap { listed.contains($0) ? nil : identify($0) }
    if let announced, unlisted[announced] != direct { unlisted[announced] = direct }
    for element in listed {
      guard let id = identify(element) else { continue }
      // The list supersedes a different element at the same number, not a matching event.
      if let previous = unlisted[id], previous != element { unlisted[id] = nil }
      if element == direct, unlisted[id] == nil { unlisted[id] = element }
      if unlisted[id] != nil { matched.insert(id) }
      if manageable(id, element) { result.append((id, element)) }
    }
    for (id, element) in unlisted where !matched.contains(id) {
      guard id == announced || identify(element) == id else {
        unlisted[id] = nil
        continue
      }
      // Creation can precede WindowServer visibility. Retry without routing it yet.
      if manageable(id, element), confirmed(id, element) { result.append((id, element)) }
    }
    return result
  }
}

/// Changes to tracked windows and their availability to the layout in one reconcile.
public struct WindowDelta: Equatable, Sendable {
  public var added: [WindowID] = []
  public var removed: [WindowID] = []
  /// A removed tile whose live host was proven to belong to another tile.
  var joined: [WindowID: WindowID] = [:]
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

  public var isEmpty: Bool { added.isEmpty && removed.isEmpty && !listingChanged }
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

  mutating func rename(_ original: WindowName, to input: String?) -> Bool {
    guard let input, self == original else { return false }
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
/// A window that drops out of its app's Accessibility list (a background Finder tab, a window on
/// another macOS Space, an app mid-update) stays tracked while the window server still has it.
/// It closes only when its app quits, or when it is gone from the window server on
/// `closureMisses` consecutive reconciles.
public struct WindowTracker: WindowTracking, Equatable, Sendable {
  public static let closureMisses = 2

  private struct Tracked: Equatable, Sendable {
    var name: WindowName
    var misses = 0
  }

  private var tracked: [WindowID: Tracked] = [:]
  /// Tracked windows the app's Accessibility list currently includes.
  public private(set) var listed: Set<WindowID> = []

  public init() {}

  public var windows: Set<WindowID> { Set(tracked.keys) }

  public func name(of window: WindowID) -> WindowName? { tracked[window]?.name }

  public func isPresent(_ window: WindowID) -> Bool { listed.contains(window) }

  /// Nil cancels. A blank submission clears the nickname without touching the app's title.
  @discardableResult
  public mutating func rename(_ original: WindowName, to input: String?) -> Bool {
    tracked[original.window]?.name.rename(original, to: input) ?? false
  }

  /// The tracked window with WindowServer `number`, else one owned by `reported`. Numbers are
  /// unique across processes, while Accessibility can report a pid other than the owner's.
  public func window(numbered number: Int, reported: Int32) -> WindowID {
    tracked.keys.first { $0.number == number } ?? WindowID(pid: reported, number: number)
  }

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
  @discardableResult
  public mutating func reconcile(
    pid: Int32, listed now: [WindowID]?, alive: Set<WindowID>?, replaced: Set<WindowID> = [],
    afterPause: Bool = false
  ) -> WindowDelta {
    guard let now else { return WindowDelta() }
    var delta = WindowDelta()
    let present = Set(now)
    for window in now {
      if listed.insert(window).inserted { delta.listingChanged = true }
      if tracked[window] == nil {
        delta.added.append(window)
      } else if replaced.contains(window), delta.replaced.insert(window).inserted {
        delta.listingChanged = true
      } else {
        tracked[window]?.misses = 0
        continue
      }
      tracked[window] = Tracked(name: WindowName(window: window))
    }
    for window in tracked.keys.sorted(by: order)
    where window.pid == pid && !present.contains(window) {
      if listed.remove(window) != nil { delta.listingChanged = true }
      let missed = alive?.contains(window) ?? true ? 0 : (tracked[window]?.misses ?? 0) + 1
      if missed >= (afterPause ? 1 : Self.closureMisses) {
        tracked[window] = nil
        delta.removed.append(window)
      } else {
        tracked[window]?.misses = missed
      }
    }
    return delta
  }

  /// Drops every window of apps no longer running. Quitting or crashing is definitive closure.
  @discardableResult
  public mutating func retainApps(_ running: Set<Int32>) -> WindowDelta {
    let gone = tracked.keys.filter { !running.contains($0.pid) }.sorted(by: order)
    var delta = WindowDelta(removed: gone)
    for window in gone {
      tracked[window] = nil
      if listed.remove(window) != nil { delta.listingChanged = true }
    }
    return delta
  }

  private func order(_ a: WindowID, _ b: WindowID) -> Bool {
    (a.pid, a.number) < (b.pid, b.number)
  }
}

/// Spaces to arrange again because a window was minimized or restored. Some apps keep a
/// minimized window in their Accessibility list, so the tracker sees no change and only the
/// window's own state tells. Repeated notifications and several windows share one reflow.
public struct MinimizeReflow: Equatable, Sendable {
  /// The windows each shown Space's last arrangement included.
  private var arranged: [SpaceID: Set<WindowID>] = [:]
  /// Spaces waiting for the one scheduled reflow.
  public private(set) var pending: Set<SpaceID> = []

  public init() {}

  /// Call after every arrangement of `space` with the windows it included.
  public mutating func arranged(_ space: SpaceID, _ windows: [WindowID]) {
    arranged[space] = windows.isEmpty ? nil : Set(windows)
  }

  func included(_ window: WindowID, in space: SpaceID) -> Bool {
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
    defer { pending.insert(space) }
    return pending.isEmpty
  }

  /// The Spaces the scheduled reflow arranges; none when displays began settling since.
  public mutating func take(settling: Bool) -> Set<SpaceID> {
    defer { pending = [] }
    return settling ? [] : pending
  }
}

extension SpaceModel {
  /// Applies a tracker delta: new windows join the focused Space, closed ones leave theirs.
  public mutating func apply(_ delta: WindowDelta) {
    for window in delta.added { adopt(window) }
    for window in delta.removed { remove(window) }
  }
}
