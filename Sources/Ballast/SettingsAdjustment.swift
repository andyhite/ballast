import AppKit
import Observation

/// SwiftUI can end a slider edit on every arrow repeat, and the first repeat can
/// take longer than the save delay. Track the press independently of value changes.
@MainActor
@Observable
final class SettingsAdjustment {
  private var monitor: Any?
  private var arrows: Set<NSEvent.SpecialKey> = []
  private(set) var dragging = false

  func start() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
      if let key = event.specialKey {
        MainActor.assumeIsolated { self?.keyChanged(key, down: event.type == .keyDown) }
      }
      return event
    }
  }

  func keyChanged(_ key: NSEvent.SpecialKey, down: Bool) {
    switch key {
    case .leftArrow, .rightArrow, .upArrow, .downArrow:
      if down { arrows.insert(key) } else { arrows.remove(key) }
    default: break
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    reset()
  }

  func reset() {
    arrows.removeAll()
    dragging = false
  }

  func isHeld(mouseDown: Bool = NSEvent.pressedMouseButtons & 1 != 0) -> Bool {
    mouseDown || !arrows.isEmpty
  }

  func sliderEditing(
    _ editing: Bool, mouseDown: Bool = NSEvent.pressedMouseButtons & 1 != 0,
    save: () -> Void
  ) {
    if editing {
      dragging = mouseDown
    } else if dragging {
      dragging = false
      save()
    }
  }
}
