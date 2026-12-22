import AppKit
import BallastCore

/// Borderless-game state for the immersive Space. `suspended`: native or exclusive full screen,
/// which macOS already handles, so Ballast adds no Space of its own.
struct FullScreenSnapshot: Equatable {
  var suspended: Bool
  var spaces: [WindowID: UInt32]
  var focused: WindowID?
  /// Tracked windows currently showing on their display: not hidden, minimized or covered.
  var visible: Set<WindowID> = []
  /// Includes games behind a desktop window. They still need hiding on a Space switch.
  var onScreen: Set<WindowID> = []
}

extension CGRect {
  fileprivate var area: CGFloat { isNull ? 0 : width * height }
}

/// Resolve private SkyLight queries and overlay positioning at runtime.
enum WindowGeometry {
  private static func load<T>(_ name: String, as type: T.Type) -> T? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
    return unsafeBitCast(symbol, to: type)
  }

  private typealias Connection = @convention(c) () -> Int32
  private typealias OrderedIn =
    @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<UInt8>) -> Int32
  private typealias Bounds =
    @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<CGRect>) -> Int32
  private typealias Move = @convention(c) (Int32, CGWindowID, UnsafePointer<CGPoint>) -> Int32
  private typealias Query = @convention(c) (Int32, CFArray, UInt) -> Unmanaged<CFTypeRef>?
  private typealias Iterator = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
  private typealias Advance = @convention(c) (CFTypeRef) -> Bool
  private typealias Radii = @convention(c) (CFTypeRef, CFIndex) -> Unmanaged<CFArray>?

  private static let connection = load("SLSMainConnectionID", as: Connection.self)?()
  private static let orderedIn = load("SLSWindowIsOrderedIn", as: OrderedIn.self)
  private static let bounds = load("SLSGetWindowBounds", as: Bounds.self)
  private static let move = load("SLSMoveWindow", as: Move.self)
  private static let query = load("SLSWindowQueryWindows", as: Query.self)
  private static let iterator = load("SLSWindowQueryResultCopyWindows", as: Iterator.self)
  private static let advance = load("SLSWindowIteratorAdvance", as: Advance.self)
  private static let radii =
    load("SLSWindowIteratorGetResolvedCornerRadii", as: Radii.self)
    ?? load("SLSWindowIteratorGetCornerRadii", as: Radii.self)
  private typealias ActiveSpace = @convention(c) (Int32) -> UInt64
  private typealias SpaceType = @convention(c) (Int32, UInt64) -> Int32
  private static let activeSpace = load("SLSGetActiveSpace", as: ActiveSpace.self)
  private static let spaceType = load("SLSSpaceGetType", as: SpaceType.self)

  /// Live immersive state. nil when the window list is unavailable, so callers keep what they had.
  @MainActor static func fullScreenSnapshot(
    config: Configuration, known: Set<WindowID>
  ) -> FullScreenSnapshot? {
    var type: Int32?
    if let connection, let activeSpace, let spaceType {
      let space = activeSpace(connection)
      if space != 0 { type = spaceType(connection, space) }
    }
    let presentation = NSApp.currentSystemPresentationOptions
    let screens = NSScreen.screens
    let height = screens.first?.frame.height ?? 0
    let displays: [(id: UInt32, frame: CGRect)] = screens.compactMap {
      guard
        let id = ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
          .uint32Value
      else { return nil }
      return (id, ScreenArea.flip($0.frame, height))
    }
    if suspendsManagement(
      spaceType: type, presentation: presentation,
      captured: displays.contains { CGShieldingWindowID($0.id) != kCGNullWindowID })
    {
      return FullScreenSnapshot(suspended: true, spaces: [:], focused: nil)
    }
    let me = ProcessInfo.processInfo.processIdentifier
    let front = NSWorkspace.shared.frontmostApplication.map(\.processIdentifier).flatMap {
      $0 == me ? nil : $0
    }
    // optionAll is costly: only needed to see known games Ballast hid or that left the screen.
    let options: CGWindowListOption =
      known.isEmpty ? [.optionOnScreenOnly, .excludeDesktopElements] : [.excludeDesktopElements]
    guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    var forced = Set<pid_t>()
    for pid in Set(known.map(\.pid)).union(front.map { [$0] } ?? []) {
      let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
      if config.rule(for: bundle)?.policy == .immersive { forced.insert(pid) }
    }
    if let front, presentation.contains([.hideDock, .hideMenuBar]) { forced.insert(front) }
    return snapshot(
      windows: windows, displays: displays, front: front, known: known, forced: forced)
  }

  static func suspendsManagement(
    spaceType: Int32?, presentation: NSApplication.PresentationOptions,
    captured: @autoclosure () -> Bool
  ) -> Bool {
    spaceType == 4 || presentation.contains(.fullScreen) || captured()
  }

  /// `windows` is front to back. Known games persist while hidden; new ones come only from the
  /// front app's topmost on-screen window.
  static func snapshot(
    windows: [[String: Any]], displays: [(id: UInt32, frame: CGRect)], front: pid_t?,
    known: Set<WindowID>, forced: Set<pid_t>
  ) -> FullScreenSnapshot {
    var out = FullScreenSnapshot(suspended: false, spaces: [:], focused: nil)
    var frontDecided = false
    var topCover: [UInt32: WindowID] = [:]
    for window in windows {
      guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
        !known.isEmpty || pid == front,
        let number = window[kCGWindowNumber as String] as? Int,
        let layer = window[kCGWindowLayer as String] as? Int, layer >= 0,
        (window[kCGWindowAlpha as String] as? Double) != 0,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty
      else { continue }
      let id = WindowID(pid: pid, number: number)
      let onScreen = window[kCGWindowIsOnscreen as String] as? Bool ?? false
      let candidate = pid == front && onScreen && !frontDecided
      let tracked = known.contains(id)
      guard candidate || tracked || (onScreen && layer == 0) else { continue }
      let exact = displays.first { $0.frame == frame }
      let overlap =
        exact
        ?? displays.max {
          $0.frame.intersection(frame).area < $1.frame.intersection(frame).area
        }.flatMap { $0.frame.intersects(frame) ? $0 : nil }
      let isForced = forced.contains(pid)
      let display = exact?.id ?? (isForced ? overlap?.id : nil)
      if onScreen, layer == 0 || exact != nil, let screen = overlap?.id, topCover[screen] == nil {
        topCover[screen] = id
      }
      let primary = candidate && (layer == 0 || exact != nil)
      if primary { frontDecided = true }
      guard let display, tracked || primary else { continue }
      out.spaces[id] = display
      if onScreen { out.onScreen.insert(id) }
      if primary || (onScreen && topCover[display] == id) { out.visible.insert(id) }
      if primary { out.focused = id }
      if known.isEmpty, frontDecided { break }
    }
    return out
  }

  /// A window on another desktop can still be ordered in despite not being on screen.
  static func isOrderedOut(_ number: Int) -> Bool {
    var ordered: UInt8 = 1
    guard let id = CGWindowID(exactly: number), let connection, let orderedIn,
      orderedIn(connection, id, &ordered) == 0
    else { return false }
    return ordered == 0
  }

  /// Unlike AX notifications, a bounds lookup doesn't wait for the dragged app's event loop.
  static func frame(of number: Int) -> CGRect? {
    var frame = CGRect.zero
    guard let id = CGWindowID(exactly: number), let connection, let bounds,
      bounds(connection, id, &frame) == 0, !frame.isEmpty
    else { return nil }
    return frame
  }

  /// Move only our own click-through panel. AppKit queues origin changes for a later frame.
  static func moveOverlay(_ id: CGWindowID, to origin: CGPoint) -> Bool {
    guard let connection, let move, id != 0 else { return false }
    var point = origin
    return move(connection, id, &point) == 0
  }

  /// Clockwise from the top left, in points. Query on focus/size changes, not every move.
  static func corners(of number: Int) -> [CGFloat] {
    guard let connection, let query, let iterator, let advance, let radii,
      let result = query(connection, [NSNumber(value: number)] as CFArray, 0)?.takeRetainedValue(),
      let cursor = iterator(result)?.takeRetainedValue(), advance(cursor),
      let values = radii(cursor, 0)?.takeRetainedValue() as? [Double],
      values.count == 1 || values.count == 4, values.allSatisfy({ $0.isFinite && $0 >= 0 }),
      values.contains(where: { $0 > 0 })
    else {
      // Apps drawing their own rounded chrome can report four zeros.
      let standard: CGFloat = if #available(macOS 26, *) { 16 } else { 10 }
      return Array(repeating: standard, count: 4)
    }
    if values.count == 1 { return Array(repeating: CGFloat(values[0]), count: 4) }
    return values.map { CGFloat($0) }
  }
}
