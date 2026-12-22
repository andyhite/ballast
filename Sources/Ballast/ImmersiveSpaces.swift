import BallastCore

extension WindowAction {
  var navigatesSpaces: Bool {
    switch self {
    case .showSpace, .showSpaceAt, .showSpaceBefore, .showSpaceAfter, .showPreviousSpace,
      .focusDisplay:
      true
    default: false
    }
  }
}

/// A full-display window sits above a desktop Space. Keep its normal membership and order
/// intact underneath, without assigning a persistent Space ID or changing the display setup.
struct ImmersiveSpaces: Equatable {
  struct Entry: Identifiable, Equatable {
    let id: WindowID
    let screen: UInt32
    let name: String
    let visible: Bool
    let onScreen: Bool
  }

  enum Route: Equatable {
    case game(WindowID)
    case desktop(SpaceID, hiding: [WindowID])
    case ordinary, unavailable
  }

  private(set) var entries: [Entry] = []
  private(set) var focused: WindowID?
  private var previousGame: WindowID?
  private var previousDesktop: SpaceID?

  func covering(_ screen: UInt32) -> WindowID? {
    entries.first { $0.screen == screen && $0.visible }?.id
  }

  func gamesToHide(on screen: UInt32) -> [WindowID] {
    entries.compactMap { $0.screen == screen && $0.onScreen ? $0.id : nil }
  }

  mutating func update(
    _ snapshot: FullScreenSnapshot, spaces: [SpaceSummary], hidden: Set<WindowID> = [],
    name: (WindowID) -> String
  ) {
    let old = entries
    // macOS can remove hidden render surfaces from the WindowServer list entirely.
    let retained = old.map(\.id).filter { snapshot.spaces[$0] != nil || hidden.contains($0) }
    let added = snapshot.spaces.keys.filter { !retained.contains($0) }.sorted {
      $0.number < $1.number
    }
    entries = (retained + added).compactMap { id in
      let existing = old.first { $0.id == id }
      guard let screen = snapshot.spaces[id] ?? existing?.screen else { return nil }
      let visible = !hidden.contains(id) && snapshot.visible.contains(id)
      return Entry(
        id: id, screen: screen, name: existing?.name ?? name(id), visible: visible,
        onScreen: visible || (!hidden.contains(id) && snapshot.onScreen.contains(id)))
    }
    let next = snapshot.focused.flatMap { hidden.contains($0) ? nil : $0 }
    if focused != next {
      previousGame = focused
      previousDesktop = spaces.first(where: \.focused)?.id
      focused = next
    }
    if let previousGame, !retained.contains(previousGame) { self.previousGame = nil }
  }

  mutating func desktopChanged() {
    if focused == nil { previousGame = nil }
  }

  func route(
    _ action: WindowAction, spaces: [SpaceSummary], screens: @autoclosure () -> [ScreenArea]
  )
    -> Route
  {
    guard !entries.isEmpty else { return .ordinary }
    func desktop(_ space: SpaceSummary) -> Route {
      .desktop(space.id, hiding: space.screen.map(gamesToHide) ?? [])
    }
    let current = spaces.first(where: \.focused)
    let screen = entries.first { $0.id == focused }?.screen ?? current?.screen
    switch action {
    case .showSpace(let id):
      return spaces.first { $0.id == id }.map(desktop) ?? .unavailable
    case .showSpaceAt(let index):
      return spaces.indices.contains(index) ? desktop(spaces[index]) : .unavailable
    case .showPreviousSpace:
      if let previousGame { return .game(previousGame) }
      guard focused != nil else { return .ordinary }
      let target =
        spaces.first { $0.id == previousDesktop }
        ?? spaces.first { $0.screen == screen && $0.shown }
      return target.map(desktop) ?? .unavailable
    case .showSpaceBefore, .showSpaceAfter:
      let games = entries.filter { $0.screen == screen }
      let last = spaces.last { $0.screen == screen }
      if let index = games.firstIndex(where: { $0.id == focused }) {
        if action == .showSpaceBefore && index == 0 { return last.map(desktop) ?? .unavailable }
        let next = index + (action == .showSpaceAfter ? 1 : -1)
        return games.indices.contains(next) ? .game(games[next].id) : .unavailable
      }
      if action == .showSpaceAfter, current?.id == last?.id, let first = games.first {
        return .game(first.id)
      }
      return .ordinary
    case .focusDisplay(let heading):
      let displays = screens()
      guard let origin = displays.first(where: { $0.id == screen }),
        let target = WindowActions.nearest(
          from: origin.frame, toward: heading, among: displays.map { ($0.id, $0.frame) })
      else { return .unavailable }
      if let game = covering(target) { return .game(game) }
      return spaces.first { $0.screen == target && $0.shown }.map(desktop) ?? .unavailable
    default: return focused == nil ? .ordinary : .unavailable
    }
  }
}
