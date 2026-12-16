import AppKit
import BallastCore

/// Resolve toggles on the worker, in input order. Every panel callback belongs to one session.
enum CompareRequest: Sendable {
  case toggle
  case choose(UUID, WindowName)
  case resize(UUID, CGFloat)
  case dismiss(UUID)
  case escape(UUID)

  func apply(
    to session: inout SpaceSession, desktop: some CompareDesktop, config: Configuration,
    minimums: [WindowID: CGSize], isFixed: (WindowID) -> Bool, focused: () -> WindowID?,
    tracker: some WindowTracking, isLive: (WindowID) -> Bool
  ) throws(CompareRefusal) {
    let id: UUID
    let callback: CompareSession.Callback
    var fixed: Set<WindowID> = []
    switch self {
    case .toggle:
      guard let active = session.comparison.id else {
        guard let window = focused() else { throw .wrongPhase }
        try session.startComparison(
          focused: window, desktop: desktop, config: config, minimums: minimums,
          fixed: isFixed(window) ? [window] : [], pickerMinimum: CGSize(width: 280, height: 180))
        session.endComparisonIfFocusMoved(desktop: desktop)
        return
      }
      (id, callback) = (active, .dismiss)
    case .choose(let token, let name):
      guard token == session.comparison.id, case .picking = session.comparison.phase else {
        throw .wrongPhase
      }
      guard tracker.name(of: name.window) == name, isLive(name.window) else {
        throw .unavailable(name.window)
      }
      if isFixed(name.window) { fixed.insert(name.window) }
      (id, callback) = (token, .select(name.window))
    case .resize(let token, let delta): (id, callback) = (token, .resize(delta))
    case .dismiss(let token): (id, callback) = (token, .dismiss)
    case .escape(let token): (id, callback) = (token, .escape)
    }
    try session.updateComparison(
      callback, id: id, desktop: desktop, config: config, minimums: minimums, fixed: fixed)
  }
}

/// The worker's publication owns both panels. A rejected selection keeps the same search field.
@MainActor
final class CompareHost {
  private(set) var picker: OverviewPanel?
  private(set) var divider: CompareDivider?
  private var id: UUID?
  private let present: (NSPanel) -> Void

  init(
    present: @escaping (NSPanel) -> Void = { panel in
      if panel.canBecomeKey {
        panel.makeKeyAndOrderFront(nil)
      } else {
        panel.orderFrontRegardless()
      }
    }
  ) {
    self.present = present
  }

  func update(
    _ state: ObserverState, primaryHeight: CGFloat, previews: WindowPreviews,
    send: @escaping (CompareRequest) -> Void
  ) {
    guard let comparison = state.comparison, let id = comparison.id else { return dismiss() }
    if id != self.id {
      dismiss()
      self.id = id
    }
    switch comparison.phase {
    case .picking(let original, let split):
      if let picker { return picker.picker.update(state) }
      let panel = OverviewPanel(
        frame: ScreenArea.flip(split.right, primaryHeight),
        picker: OverviewPicker(state: state, excluding: original.window), previews: previews,
        compare: { window in
          guard let window else { return send(.escape(id)) }
          if let name = window.name { send(.choose(id, name)) }
        })
      picker = panel
      present(panel)
    case .active(_, _, let split):
      picker?.dismiss(restore: false)
      picker = nil
      if let divider { return divider.update(split: split, primaryHeight: primaryHeight) }
      let panel = CompareDivider(split: split, primaryHeight: primaryHeight) {
        send(.resize(id, $0))
      }
      divider = panel
      present(panel)
    case .idle, .returning: dismiss()
    }
  }

  func dismiss() {
    picker?.dismiss(restore: false)
    picker = nil
    divider?.orderOut(nil)
    divider = nil
    id = nil
  }
}
