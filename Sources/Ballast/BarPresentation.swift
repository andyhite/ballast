import AppKit
import BallastCore
import SwiftUI

@MainActor @Observable
final class BarPresentation {
  enum Phase { case hidden, shown, dismissing }
  var phase: Phase
  var style: Configuration.BarAnimation
  var slideDistance = ScreenArea.barHeight
  @ObservationIgnored var spaces = CGRect.null
  @ObservationIgnored var apps = CGRect.null
  @ObservationIgnored var updateHitTesting: () -> Void = {}

  init(config: Configuration) {
    phase = config.barAutoHide ? .hidden : .shown
    style = config.barAnimation
  }

  func transition(show: Bool) {
    let animation: Animation
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      animation = .easeOut(duration: 0.12)
    } else {
      switch style {
      case .slide:
        animation = show ? .smooth(duration: 0.32) : .easeIn(duration: 0.2)
      case .pop:
        animation = show ? .snappy(duration: 0.28) : .easeIn(duration: 0.165)
      case .fade:
        animation = show ? .easeOut(duration: 0.2) : .easeIn(duration: 0.15)
      }
    }
    withAnimation(animation, completionCriteria: .removed) {
      phase = show ? .shown : .dismissing
    } completion: { [weak self] in
      // Reset the next pop's starting scale only once the burst is invisible.
      if !show, self?.phase == .dismissing { self?.phase = .hidden }
    }
  }
}

struct BarMotion: ViewModifier {
  let presentation: BarPresentation
  let region: ReferenceWritableKeyPath<BarPresentation, CGRect>
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    let shown = presentation.phase == .shown
    let style = reduceMotion ? .fade : presentation.style
    let scale: CGFloat = presentation.phase == .hidden ? 0.84 : 1.06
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
      .scaleEffect(style == .pop && !shown ? scale : 1)
      .offset(y: style == .slide && !shown ? -presentation.slideDistance : 0)
      .opacity(shown || style == .slide ? 1 : 0)
      .accessibilityHidden(!shown)
  }
}
