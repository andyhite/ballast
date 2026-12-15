import AppKit
import BallastCore
import SwiftUI

@MainActor @Observable
final class BarPresentation {
  enum Phase { case hidden, shown, dismissing }
  var phase: Phase
  var slideDistance = ScreenArea.barHeight
  @ObservationIgnored weak var panel: NSPanel?
  var drag: BarDrag?

  func endDrag() {
    drag?.cancel()
    drag = nil
  }

  @ObservationIgnored var spaces = CGRect.null
  @ObservationIgnored var apps = CGRect.null
  @ObservationIgnored var updateHitTesting: () -> Void = {}

  init(config: Configuration) {
    phase = config.barAutoHide ? .hidden : .shown
  }

  func transition(show: Bool) {
    let animation: Animation? =
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      ? nil : (show ? .smooth(duration: 0.3) : .easeIn(duration: 0.2))
    withAnimation(animation, completionCriteria: .removed) {
      phase = show ? .shown : .dismissing
    } completion: { [weak self] in
      if !show, self?.phase == .dismissing { self?.phase = .hidden }
    }
  }
}

struct BarMotion: ViewModifier {
  let presentation: BarPresentation
  let region: ReferenceWritableKeyPath<BarPresentation, CGRect>

  func body(content: Content) -> some View {
    let shown = presentation.phase == .shown
    content
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: { frame in
        presentation[keyPath: region] = frame
        presentation.updateHitTesting()
      }
      .onDisappear {
        presentation[keyPath: region] = .null
        presentation.updateHitTesting()
      }
      .offset(y: shown ? 0 : -presentation.slideDistance)
      .accessibilityHidden(!shown)
  }
}
