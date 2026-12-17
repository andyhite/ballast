/// A display rectangle in macOS global display coordinates: origin at the primary display's
/// bottom-left, y growing upward (the `NSScreen.frame` convention). Origins may be negative.
public struct DisplayFrame: Equatable, Sendable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

/// One display as macOS reports it. `id` is a runtime handle and never part of a saved key.
public struct DisplayDescriptor: Equatable, Sendable {
  public var id: UInt32
  public var isBuiltIn: Bool
  public var frame: DisplayFrame
  /// The display this one mirrors, if it is a mirror of another.
  public var mirrorOf: UInt32?

  public init(id: UInt32, isBuiltIn: Bool, frame: DisplayFrame, mirrorOf: UInt32? = nil) {
    self.id = id
    self.isBuiltIn = isBuiltIn
    self.frame = frame
    self.mirrorOf = mirrorOf
  }
}

/// The part of a display a Space can be assigned to.
public enum ScreenRole: Hashable, Sendable {
  case builtIn
  /// 1-based position among external displays: left to right, then top to bottom.
  case external(Int)
}

/// A display setup: whether the built-in display is active and how many externals are.
/// Handles, bounds and resolutions are deliberately absent, so replacing a monitor,
/// reordering enumeration or changing resolution never changes the setup.
public struct DisplaySetup: Hashable, Sendable {
  public let hasBuiltIn: Bool
  public let externalCount: Int
  /// The most externals a setup may have. Apple silicon Macs drive at most 8 natively; 16
  /// leaves room for DisplayLink and AirPlay, and bounds what a config file can make Ballast
  /// allocate per setup.
  public static let maxExternals = 16

  public init(hasBuiltIn: Bool, externalCount: Int) {
    self.hasBuiltIn = hasBuiltIn
    self.externalCount = max(0, externalCount)
  }

  /// Stable text form for persistence.
  public var key: String { "builtin:\(hasBuiltIn ? 1 : 0)|external:\(externalCount)" }

  /// Every role this setup has, built-in first.
  public var roles: [ScreenRole] {
    (hasBuiltIn ? [.builtIn] : []) + (0..<externalCount).map { .external($0 + 1) }
  }
}

/// The recognized setup and which current display handle fills each of its roles.
public struct DisplayPlacement: Equatable, Sendable {
  public let setup: DisplaySetup
  public let displays: [ScreenRole: UInt32]
}

public enum SetupRecognition: Equatable, Sendable {
  /// No active display: placement must wait rather than invent a setup.
  case suspended
  case recognized(DisplayPlacement)
}

public enum SetupRecognizer {
  /// - Parameter displays: the active logical displays, in any order. Mirrored displays collapse
  ///   into the display they mirror, which counts as the built-in if any member is built-in.
  public static func recognize(_ displays: [DisplayDescriptor]) -> SetupRecognition {
    let ids = Set(displays.map(\.id))
    var logical: [(display: DisplayDescriptor, isBuiltIn: Bool)] = []
    for display in displays {
      if let master = display.mirrorOf, master != display.id, ids.contains(master) { continue }
      let mirrors = displays.filter { $0.mirrorOf == display.id && $0.id != display.id }
      logical.append((display, display.isBuiltIn || mirrors.contains(where: \.isBuiltIn)))
    }
    guard !logical.isEmpty else { return .suspended }

    let builtIn = logical.first(where: \.isBuiltIn)
    let externals = logical.filter { $0.display.id != builtIn?.display.id }
      .map(\.display)
      .sorted(by: externalOrder)

    var assigned: [ScreenRole: UInt32] = [:]
    if let builtIn { assigned[.builtIn] = builtIn.display.id }
    for (index, display) in externals.enumerated() { assigned[.external(index + 1)] = display.id }
    let setup = DisplaySetup(hasBuiltIn: builtIn != nil, externalCount: externals.count)
    return .recognized(DisplayPlacement(setup: setup, displays: assigned))
  }

  /// Left to right, then top to bottom (larger y is higher). The id only breaks exact ties.
  private static func externalOrder(_ a: DisplayDescriptor, _ b: DisplayDescriptor) -> Bool {
    if a.frame.x != b.frame.x { return a.frame.x < b.frame.x }
    let aTop = a.frame.y + a.frame.height
    let bTop = b.frame.y + b.frame.height
    if aTop != bTop { return aTop > bTop }
    return a.id < b.id
  }
}
