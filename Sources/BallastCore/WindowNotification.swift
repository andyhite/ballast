import ApplicationServices

/// Resolve the owner and window only when the notification needs them. In particular,
/// destruction can arrive without a usable window, and Dock events have no tracked owner.
package enum WindowNotification: Equatable {
  case ignore
  case desktop(DesktopOutline.Event)
  case application([Step])
  case window(WindowEvent)

  package enum Step {
    case logApp, logWindow, invalidateBars, reconcileCreated, reconcile, visibilityChanged, focus
    case refreshOutline
  }

  package init(_ name: String, paused: Bool) {
    if paused {
      self = .ignore
    } else if let event = DesktopOutline.Event(rawValue: name) {
      self = .desktop(event)
    } else {
      switch name {
      case kAXWindowCreatedNotification:
        self = .application([.logApp, .reconcileCreated, .refreshOutline])
      case kAXUIElementDestroyedNotification:
        self = .application([.logApp, .invalidateBars, .reconcile, .refreshOutline])
      case kAXApplicationHiddenNotification, kAXApplicationShownNotification:
        self = .application([.logApp, .reconcile, .visibilityChanged, .refreshOutline])
      case kAXFocusedWindowChangedNotification:
        self = .application([.reconcile, .focus, .refreshOutline])
      case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
        self = .window(.minimize)
      case kAXTitleChangedNotification: self = .window(.title)
      case kAXMovedNotification: self = .window(.move)
      case kAXResizedNotification: self = .window(.resize)
      default: self = .application([.logWindow])
      }
    }
  }
}

package enum WindowEvent: Equatable {
  case minimize, title, move, resize

  package struct Tile {
    let id: WindowID
    let attached: Bool
    let comparing: Bool
    let dragging: Bool
    let outlined: Bool

    package init(
      _ id: WindowID, attached: Bool = false, comparing: Bool = false, dragging: Bool = false,
      outlined: Bool = false
    ) {
      self.id = id
      self.attached = attached
      self.comparing = comparing
      self.dragging = dragging
      self.outlined = outlined
    }
  }

  package enum Action: Equatable {
    case ignore
    case checkComparison(WindowID, refreshOutline: Bool)
    case minimize(WindowID?)
    case readTitle(WindowID)
    case watchMove(WindowID)
    case reattach(WindowID)
    case checkParking(WindowID)
    case readFrame(WindowID, tryLiveDrag: Bool)
  }

  package var isGeometry: Bool { self == .move || self == .resize }

  /// Check eligibility before verifying a native tab target, which can require AX reads.
  package func acceptsAttached(watchingTitle: Bool) -> Bool {
    isGeometry || (self == .title && watchingTitle)
  }

  package func action(
    for tile: Tile?, buttonDown: Bool, concealment: Concealment.Method? = nil,
    settling: Bool = false
  ) -> Action {
    if self == .minimize { return .minimize(tile?.id) }
    guard let tile else { return .ignore }
    if self == .title { return .readTitle(tile.id) }
    if case .parked = concealment {
      return settling || tile.comparing ? .ignore : .checkParking(tile.id)
    }
    if tile.attached {
      guard self == .move else { return .ignore }
      return buttonDown ? .watchMove(tile.id) : .reattach(tile.id)
    }
    if tile.comparing { return .checkComparison(tile.id, refreshOutline: tile.outlined) }
    return .readFrame(tile.id, tryLiveDrag: tile.dragging)
  }

  package func checksFloatReturn(fullscreen: Bool?) -> Bool {
    self == .resize && fullscreen == false
  }

  /// Sample settling after the frame read: an AX request can span a display change.
  package static func recordsFrame(settling: Bool, concealed: Bool) -> Bool {
    !settling && !concealed
  }

  package enum Feedback {
    case updateDrag, refreshOutline, ignore
  }

  /// Recording a user move can itself start a drag.
  package static func feedback(dragging: Bool, outlined: Bool) -> Feedback {
    if dragging { return .updateDrag }
    return outlined ? .refreshOutline : .ignore
  }
}

package struct DesktopOutline {
  package enum Event: String, CaseIterable {
    case enter = "AXExposeShowDesktop"
    case exit = "AXExposeExit"
  }

  package private(set) var exposed = false

  package init() {}

  package mutating func receive(_ event: Event) {
    exposed = event == .enter
  }

  package func visible(_ focus: WindowFrame?) -> WindowFrame? {
    exposed ? nil : focus
  }
}
