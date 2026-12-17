import CoreGraphics

extension SpaceSession {
  /// Hides the attached windows of Spaces no display shows and shows those of shown Spaces,
  /// whichever transition changed what the displays show (`PlacementPlan` decides). Best
  /// effort, unlike members: a window that will not park stays where it is and the transition
  /// still stands. The hides are recorded before any moves, so a crash cannot strand one.
  mutating func syncAttached(
    desktop: some SpaceDesktop, didPark: (WindowID) -> Void = { _ in }
  ) {
    guard let plan = plan(screens: desktop.screens) else { return }
    let client = desktop.client
    var hide: [WindowID] = []
    var pending: [WindowID: CGRect] = [:]
    for id in plan.conceal where model.isAttached(id) && !isComparing(id) {
      guard !desktop.hasCarriedPark(id), desktop.canRecordHide(id),
        desktop.desktopPlacement(id) == .success(true)
      else { continue }
      if concealer.concealed[id] == nil {
        guard case .success(let frame) = client.frame(of: id) else { continue }
        pending[id] = desktop.destination(of: id) ?? frame
      }
      hide.append(id)
    }
    if !pending.isEmpty, !save(pending: pending, to: desktop) { hide.removeAll() }
    for id in hide {
      if case .success(true) = concealer.conceal(
        id, restore: nil, wasHidden: concealer.concealed[id] != nil,
        screens: desktop.screens, client: client)
      {
        didPark(id)
      }
    }
    for id in plan.reveal
    where model.isAttached(id) && !isComparing(id) && isRevealable(id, desktop: desktop) {
      _ = concealer.reveal(id, screens: desktop.screens, client: client)
    }
    if !hide.isEmpty || !plan.reveal.isEmpty { save(to: desktop) }
  }
}
