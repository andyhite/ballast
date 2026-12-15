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
    window.id.pid != ownPID && window.role == "AXWindow" && window.subrole == "AXStandardWindow"
  }
}

/// Changes to tracked windows and their availability to the layout in one reconcile.
public struct WindowDelta: Equatable, Sendable {
  public var added: [WindowID] = []
  public var removed: [WindowID] = []
  /// A window can leave the layout before its closure is confirmed, or return as a tab.
  public fileprivate(set) var listingChanged = false

  public init(added: [WindowID] = [], removed: [WindowID] = []) {
    self.added = added
    self.removed = removed
  }

  public var isEmpty: Bool { added.isEmpty && removed.isEmpty && !listingChanged }
}

/// Tracks live window identities across missed, duplicated and transient notifications.
///
/// A window that drops out of its app's Accessibility list (a background Finder tab, a window on
/// another macOS Space, an app mid-update) stays tracked while the window server still has it.
/// It closes only when its app quits, or when it is gone from the window server on
/// `closureMisses` consecutive reconciles.
public struct WindowTracker: Equatable, Sendable {
  public static let closureMisses = 2

  /// Tracked windows and their consecutive reconciles gone from the window server.
  private var misses: [WindowID: Int] = [:]
  /// Tracked windows the app's Accessibility list currently includes.
  public private(set) var listed: Set<WindowID> = []

  public init() {}

  public var windows: Set<WindowID> { Set(misses.keys) }

  /// The tracked window with WindowServer `number`, else one owned by `reported`. Numbers are
  /// unique across processes, while Accessibility can report a pid other than the owner's.
  public func window(numbered number: Int, reported: Int32) -> WindowID {
    misses.keys.first { $0.number == number } ?? WindowID(pid: reported, number: number)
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
  @discardableResult
  public mutating func reconcile(pid: Int32, listed now: [WindowID]?, alive: Set<WindowID>?)
    -> WindowDelta
  {
    guard let now else { return WindowDelta() }
    var delta = WindowDelta()
    let present = Set(now)
    for window in now {
      if listed.insert(window).inserted { delta.listingChanged = true }
      if misses.updateValue(0, forKey: window) == nil { delta.added.append(window) }
    }
    for window in misses.keys.sorted(by: order) where window.pid == pid && !present.contains(window)
    {
      if listed.remove(window) != nil { delta.listingChanged = true }
      let missed = alive?.contains(window) ?? true ? 0 : misses[window, default: 0] + 1
      if missed >= Self.closureMisses {
        misses[window] = nil
        delta.removed.append(window)
      } else {
        misses[window] = missed
      }
    }
    return delta
  }

  /// Drops every window of apps no longer running. Quitting or crashing is definitive closure.
  @discardableResult
  public mutating func retainApps(_ running: Set<Int32>) -> WindowDelta {
    let gone = misses.keys.filter { !running.contains($0.pid) }.sorted(by: order)
    var delta = WindowDelta(removed: gone)
    for window in gone {
      misses[window] = nil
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

  /// Notes a minimize or restore of `window`. `eligible`: it can take part in the layout now
  /// (not minimized, fullscreen or in a hidden app). A shown Space needs a reflow when that
  /// differs from its last arrangement; a hidden Space when the window is back on screen, to
  /// hide it again. Nothing is asked while displays settle: the placement pass that follows
  /// arranges every shown Space and hides the rest. True when a reflow must be scheduled.
  public mutating func note(
    _ window: WindowID, in space: SpaceID, eligible: Bool, shown: Bool, settling: Bool
  ) -> Bool {
    guard !settling else { return false }
    let changed = shown ? (arranged[space]?.contains(window) ?? false) != eligible : eligible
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
