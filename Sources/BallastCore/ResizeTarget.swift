/// A held key or drag must not transfer to another window or a replacement layout.
package struct ResizeTarget: Sendable {
  package let name: WindowName
  package let space: SpaceID
  let screen: UInt32
  let layout: LayoutName
  let floating: Bool

  package init?(
    _ session: SpaceSession, window: WindowID, space: SpaceID, layout: LayoutName,
    tracker: some WindowTracking
  ) {
    guard let name = tracker.name(of: window),
      let screen = session.setup.current?.display(of: space),
      let current = session.model.space(space)
    else { return nil }
    self.name = name
    self.space = space
    self.screen = screen
    self.layout = layout
    floating = current.floating.contains(window)
  }

  /// Only a first key or menu step may acquire the worker's current focus.
  package static func resolve(
    in session: SpaceSession, pinned: ResizeTarget?, dragging: WindowID? = nil,
    layout: LayoutName, tracker: some WindowTracking
  ) -> ResizeTarget? {
    guard dragging == nil || pinned != nil, let id = dragging ?? session.model.focusTarget,
      session.comparison.id == nil, let space = session.model.spaceID(containing: id),
      session.isShown(space), session.concealer.concealed[id] == nil, tracker.isPresent(id),
      let current = ResizeTarget(
        session, window: id, space: space, layout: layout, tracker: tracker),
      session.layoutState(for: space)?.maximized == nil,
      pinned?.matches(current) != false
    else { return nil }
    return current
  }

  private func matches(_ current: ResizeTarget) -> Bool {
    name.window == current.name.window && name.lifetime == current.name.lifetime
      && space == current.space && screen == current.screen && layout == current.layout
      && floating == current.floating
  }
}
