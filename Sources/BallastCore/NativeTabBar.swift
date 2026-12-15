import ApplicationServices
import Foundation

extension NativeTabGroups where Bar == AXUIElement {
  /// Pass the observer's gated attribute reader. No AX calls are needed for a missing
  /// listing, and no window is discovered or identified by probing a tab button.
  public mutating func reconcile(
    listed: [WindowID]?, tracker: WindowTracker, windows: [WindowID: AXUIElement],
    attribute: (AXUIElement, String) -> CFTypeRef?
  ) {
    reconcile(listed: listed, tracker: tracker) { id in
      guard let window = windows[id] else { return nil }
      return Self.bar(in: window, attribute: attribute)
    }
  }

  public static func bar(
    in window: AXUIElement, attribute: (AXUIElement, String) -> CFTypeRef?
  ) -> AXUIElement? {
    NativeTabBar.find(
      in: window,
      children: { element in
        guard let children = attribute(element, kAXChildrenAttribute) as? [CFTypeRef],
          children.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() })
        else { return nil }
        return children as? [AXUIElement]
      },
      string: { attribute($0, $1) as? String },
      belongs: { bar in
        guard let owner = attribute(bar, kAXWindowAttribute) else { return false }
        return CFEqual(owner, window)
      })
  }
}

enum NativeTabBar {
  /// Only a single direct, window-owned tab bar is evidence. Never walk into app content.
  static func find<Element: Hashable>(
    in window: Element, children: (Element) -> [Element]?,
    string: (Element, String) -> String?, belongs: (Element) -> Bool
  ) -> Element? {
    guard let controls = children(window) else { return nil }
    var bar: Element?
    for control in controls {
      guard let role = string(control, kAXRoleAttribute) else { return nil }
      if role == kAXTabGroupRole {
        guard bar == nil else { return nil }
        bar = control
      }
    }
    guard let bar, let buttons = children(bar) else { return nil }
    var first: Element?
    for button in buttons where string(button, kAXSubroleAttribute) == "AXTabButton" {
      guard string(button, kAXRoleAttribute) == kAXRadioButtonRole else { return nil }
      if let first, first != button { return belongs(bar) ? bar : nil }
      first = button
    }
    return nil
  }
}
