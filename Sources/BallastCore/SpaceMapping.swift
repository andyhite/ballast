/// Name of a saved layout. Opaque here; the layout engines own what a name means.
public struct LayoutName: Hashable, Sendable {
  public let rawValue: String
  public init(_ rawValue: String) { self.rawValue = rawValue }

  public static let stack = LayoutName("stack")
  public static let floating = LayoutName("floating")
  public static let monocle = LayoutName("monocle")
  public static let bsp = LayoutName("bsp")
  public static let grid = LayoutName("grid")
  public static let track = LayoutName("track")
  public static let scrolling = LayoutName("scrolling")

  /// Every layout a configuration may name.
  public static let all: [LayoutName] = [stack, floating, monocle, bsp, grid, track, scrolling]
}

/// What a display setup saved for one Space: which screen role shows it and with which layout.
public struct SpaceAssignment: Equatable, Sendable {
  public var role: ScreenRole
  public var layout: LayoutName

  public init(role: ScreenRole, layout: LayoutName = .stack) {
    self.role = role
    self.layout = layout
  }
}

/// A saved mapping for one display setup. Resolution only reads it; nothing writes it back.
public struct SetupMapping: Equatable, Sendable {
  public var assignments: [SpaceID: SpaceAssignment]

  public init(assignments: [SpaceID: SpaceAssignment]) { self.assignments = assignments }
}

/// Where one Space ended up under the current setup.
public struct ResolvedSpace: Equatable, Sendable {
  public let role: ScreenRole
  public let layout: LayoutName
  /// True when this was not taken from a saved mapping (role missing from the setup, or
  /// the Space unmapped). Callers MUST NOT save a fallback.
  public let isFallback: Bool

  public init(role: ScreenRole, layout: LayoutName, isFallback: Bool) {
    self.role = role
    self.layout = layout
    self.isFallback = isFallback
  }
}

public struct SpaceResolution: Equatable, Sendable {
  /// Every Space exactly once.
  public let spaces: [SpaceID: ResolvedSpace]
  let order: [SpaceID]

  /// Spaces on a display, in Space order.
  public func spaces(on role: ScreenRole) -> [SpaceID] {
    order.filter { spaces[$0]?.role == role }
  }
}

public enum SpaceMapper {
  /// Resolves one display and layout for every Space under `setup`. Pure: the same input
  /// always gives the same result, and no Space, membership or saved mapping is created or changed.
  /// - Parameters:
  ///   - saved: the saved mapping for this setup, or nil for an unsaved one.
  public static func resolve(
    setup: DisplaySetup, spaceOrder: [SpaceID], saved: SetupMapping?
  ) -> SpaceResolution {
    let roles = setup.roles
    guard let primary = roles.first else {
      return SpaceResolution(spaces: [:], order: spaceOrder)
    }

    var resolved: [SpaceID: ResolvedSpace] = [:]
    for id in spaceOrder {
      guard let saved else {
        // Role comes from the stable ID, so removing or reordering Spaces moves no one.
        let role = roles[Int((id.rawValue &- 1) % UInt64(roles.count))]
        resolved[id] = ResolvedSpace(role: role, layout: .stack, isFallback: false)
        continue
      }
      let entry = saved.assignments[id]
      let present = entry.map { roles.contains($0.role) } ?? false
      resolved[id] = ResolvedSpace(
        role: present ? entry!.role : primary,
        layout: entry?.layout ?? .stack,
        isFallback: !present)
    }

    return SpaceResolution(spaces: resolved, order: spaceOrder)
  }

  /// The one Space each display shows: the focused Space where it is assigned, else `prior`
  /// while still assigned there, else the first. Displays with no assigned Space are absent.
  public static func shown(
    in resolution: SpaceResolution, roles: [ScreenRole], focused: SpaceID?,
    prior: [ScreenRole: SpaceID]
  ) -> [ScreenRole: SpaceID] {
    var visible: [ScreenRole: SpaceID] = [:]
    for role in roles {
      let assigned = resolution.spaces(on: role)
      if let focused, assigned.contains(focused) {
        visible[role] = focused
      } else if let prior = prior[role], assigned.contains(prior) {
        visible[role] = prior
      } else if let first = assigned.first {
        visible[role] = first
      }
    }
    return visible
  }
}
