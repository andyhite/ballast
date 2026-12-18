import BallastCore
import CoreGraphics
import Dispatch
import Synchronization

/// One main-thread layout burst publishes one snapshot. A worker hit test can consume it
/// early: the drag timer can see mouse-up before main receives the event.
@MainActor
final class SpaceBarTargets {
  typealias Targets = [(SpaceID, CGRect)]

  private struct Panel {
    var origin: CGPoint?
    var buttons: [SpaceID: CGRect] = [:]
  }

  private struct State {
    var panels: [ObjectIdentifier: Panel] = [:]
    var published: Targets? = []
    var needsPreview = false

    mutating func snapshot() -> Targets {
      if let published { return published }
      var targets: Targets = []
      for panel in panels.values {
        guard let origin = panel.origin else { continue }
        for (space, frame) in panel.buttons {
          targets.append((space, frame.offsetBy(dx: origin.x, dy: origin.y)))
        }
      }
      published = targets
      return targets
    }
  }

  private nonisolated let state = Mutex(State())
  private var scheduled = false

  /// Key by panel lifetime so a late disappearance can't erase a new display's buttons.
  func setOrigin(_ panelOrigin: CGPoint, for bar: BarPresentation) {
    let origin = bar.phase == .shown ? panelOrigin : nil
    let id = ObjectIdentifier(bar)
    update { panels in
      guard panels[id] == nil || panels[id]?.origin != origin else { return false }
      panels[id, default: Panel()].origin = origin
      return true
    }
  }

  func remove(_ bar: BarPresentation) {
    let id = ObjectIdentifier(bar)
    update { $0.removeValue(forKey: id) != nil }
  }

  func buttons(in bar: BarPresentation) -> [SpaceID: CGRect] {
    state.withLock { $0.panels[ObjectIdentifier(bar)]?.buttons ?? [:] }
  }

  func place(_ space: SpaceID, in bar: BarPresentation, at frame: CGRect?) {
    let id = ObjectIdentifier(bar)
    let changed = update { panels in
      guard panels[id] != nil, panels[id]?.buttons[space] != frame else { return false }
      panels[id]?.buttons[space] = frame
      return true
    }
    if changed { bar.drag?.cancel() }
  }

  @discardableResult
  private func update(_ change: (inout [ObjectIdentifier: Panel]) -> Bool) -> Bool {
    let changed = state.withLock { state in
      guard change(&state.panels) else { return false }
      state.published = nil
      state.needsPreview = true
      return true
    }
    if changed, !scheduled {
      scheduled = true
      DispatchQueue.main.async {
        self.scheduled = false
        _ = self.targets
      }
    }
    return changed
  }

  nonisolated var targets: Targets { state.withLock { $0.snapshot() } }

  /// A bar can slide under a stationary pointer without another window or pointer move.
  nonisolated func preview(moved: Bool) -> Targets? {
    state.withLock { state in
      guard moved || state.needsPreview else { return nil }
      state.needsPreview = false
      return state.snapshot()
    }
  }
}
