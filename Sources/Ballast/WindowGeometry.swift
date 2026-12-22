import AppKit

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

  /// SkyLight space type 4 is native full screen; AppKit's flag covers a missing or invalid lookup.
  @MainActor static var inNativeFullScreen: Bool {
    var type: Int32?
    if let connection, let activeSpace, let spaceType {
      let space = activeSpace(connection)
      if space != 0 { type = spaceType(connection, space) }
    }
    return isNativeFullScreen(
      spaceType: type, presentation: NSApplication.shared.currentSystemPresentationOptions)
  }

  static func isNativeFullScreen(
    spaceType: Int32?, presentation: NSApplication.PresentationOptions
  ) -> Bool {
    guard let spaceType, spaceType >= 0 else { return presentation.contains(.fullScreen) }
    return spaceType == 4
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
