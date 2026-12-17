import BallastCore

/// The row and focus the user saw, carried across the Accessibility queue.
struct OverviewSelection: Sendable {
  let window: WindowSummary
  let previous: WindowID?
  let previousName: WindowName?
  let app: Int32?
  var id: WindowID { window.id }

  func isCurrent(
    tracker: some WindowTracking, frontmost: Int32?, focused: Result<WindowID?, FrameError>
  ) -> Bool {
    guard case .success(let focused) = focused,
      let name = window.name, tracker.name(of: id) == name, tracker.isPresent(id)
    else { return false }
    if let previousName, tracker.name(of: previousName.window)?.lifetime != previousName.lifetime {
      return false
    }
    if focused == id { return frontmost == id.pid }
    return frontmost == app && focused == previous
  }

  /// Use the same focused layout pass for a hidden Space as for visible overflow. A general
  /// Space switch would first reveal its old front window and retile the other displays.
  func commit<D: SpaceDesktop>(
    to session: inout SpaceSession, desktop: D, settling: Bool, current: () -> Bool,
    prepare: (Space, ScreenArea) -> (LayoutPass, D)?, apply: (LayoutPass, D, [WindowID]) -> Void
  ) -> TransitionResult {
    guard !settling else { return .failure(.settling) }
    guard current(), let spaceID = session.model.spaceID(containing: id) else {
      return .failure(.notPrepared)
    }
    guard let display = session.setup.current?.display(of: spaceID),
      let screen = desktop.screens.first(where: { $0.id == display })
    else { return .failure(.noDisplay) }
    let shown = session.isShown(spaceID)
    let context = ActionContext(displays: shown ? [spaceID: screen.frame] : [:])
    let (step, rollback) = WindowActions.begin(
      .focusWindow(id), model: &session.model, setup: session.setup, context: context)
    guard step != .none else { return .failure(.notPrepared) }
    if case .focus = step, shown, !session.followsFocus.contains(spaceID),
      session.model.space(spaceID)?.stackGroup(containing: id) == nil,
      session.concealer.concealed[id] == nil
    {
      guard desktop.activate(id) else {
        session.model = rollback.model
        return .failure(.notPrepared)
      }
      return .success(SwitchReport())
    }
    guard let space = session.model.space(spaceID), let (pass, desk) = prepare(space, screen)
    else {
      session.model = rollback.model
      return .failure(.notPrepared)
    }
    return session.place(pass, rollback: rollback, focus: .activate, desktop: desk) {
      apply(pass, desk, $0)
    }
  }
}
