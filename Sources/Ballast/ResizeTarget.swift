import BallastCore

/// A held key or drag must not transfer to another window or a replacement layout.
struct ResizeTarget: Sendable {
  let name: WindowName
  let space: SpaceID
  let screen: UInt32
  let layout: LayoutName
  let floating: Bool

  func matches(
    _ session: SpaceSession, dragging: WindowID?, layout: LayoutName, tracker: some WindowTracking
  ) -> Bool {
    let id = name.window
    let key = LayoutKey(space: space, screen: screen)
    return id == (dragging ?? session.model.focusTarget) && layout == self.layout
      && session.comparison.id == nil && session.isShown(space)
      && session.setup.current?.display(of: space) == screen
      && session.model.spaceID(containing: id) == space
      && session.model.space(space)?.floating.contains(id) == floating
      && session.layoutStates[key]?.maximized == nil && session.concealer.concealed[id] == nil
      && tracker.isPresent(id) && tracker.name(of: id)?.lifetime == name.lifetime
  }
}

extension ObserverState {
  var resizeTarget: ResizeTarget? {
    guard comparison == nil, let space = spaces.first(where: \.focused), let screen = space.screen,
      let window = windows.first(where: { $0.space == space.id && $0.active }),
      let name = window.name, !window.maximized
    else { return nil }
    return ResizeTarget(
      name: name, space: space.id, screen: screen, layout: space.layout, floating: window.floating)
  }
}
