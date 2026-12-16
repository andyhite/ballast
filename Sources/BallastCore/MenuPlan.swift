extension Array where Element == SpaceSummary {
  package var menuBarLayoutTitle: String? { first(where: \.focused)?.layout.title }
}

/// What the menu bar menu offers for the focused Space's focus target, so only what applies
/// is shown and each toggle names the action available now.
public struct WindowMenu: Equatable, Sendable {
  public let window: WindowSummary
  public let layout: LayoutName
  /// Every other Space, the destinations for sending the window.
  public let sendTargets: [SpaceSummary]
  /// More than one display holds Spaces, so display headings mean something.
  public let multipleDisplays: Bool
  public let showsSwapMain: Bool

  /// Nil when the focused Space has no focus target: no window action has anything to act on.
  public init?(spaces: [SpaceSummary], windows: [WindowSummary]) {
    guard let space = spaces.first(where: \.focused),
      let window = windows.first(where: { $0.space == space.id && $0.active })
    else { return nil }
    self.window = window
    layout = space.layout
    sendTargets = spaces.filter { $0.id != space.id }
    multipleDisplays = Self.hasMultipleDisplays(spaces)
    let main = windows.first {
      $0.space == space.id && $0.listed && $0.inLayout && !$0.floating
        && ($0.stack?.active ?? $0.id) == $0.id
    }
    showsSwapMain = layout == .stack && !window.floating && main != nil && main?.id != window.id
  }

  public static func hasMultipleDisplays(_ spaces: [SpaceSummary]) -> Bool {
    Set(spaces.compactMap(\.screen)).count > 1
  }

  public var title: String {
    let label = window.name?.nickname == nil ? window.app : window.label
    return "Focused Window (\(WindowSummary.menuText(label)))"
  }
  public var floatTitle: String { window.floating ? "Tile Window" : "Float Window" }
  public var maximizeTitle: String { window.maximized ? "Restore Window Size" : "Maximize Window" }
  /// Swapping places moves tiles only; floats and the Floating layout have none to exchange.
  public var showsSwap: Bool { layout != .floating && !window.floating }
  /// Track commands act only while the Space shows Track.
  public var showsTrack: Bool { layout == .track }
}
