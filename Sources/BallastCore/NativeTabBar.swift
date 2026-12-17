import ApplicationServices
import Foundation

extension WindowDiscovery where Element == AXUIElement {
  package mutating func tabBars(
    for windows: [WindowID: AXUIElement], attribute: (AXUIElement, String) -> CFTypeRef?
  ) -> [WindowID: AXUIElement] {
    tabBars(
      for: windows,
      elements: { element, key in
        guard let children = attribute(element, key) as? [CFTypeRef],
          children.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() })
        else { return nil }
        return children as? [AXUIElement]
      },
      string: { attribute($0, $1) as? String },
      belongs: { bar, window in
        guard let owner = attribute(bar, kAXWindowAttribute) else { return false }
        return CFEqual(owner, window)
      })
  }
}

enum NativeTabBar {
  /// Only a single direct, window-owned tab bar is evidence. Never walk into app content.
  static func find<Element: Hashable>(
    in window: Element, cachedBar: Element? = nil, skipping nonTabs: [Element]? = nil,
    updateNonTabs: ([Element]?) -> Void = { _ in }, elements: (Element, String) -> [Element]?,
    string: (Element, String) -> String?, belongs: (Element) -> Bool
  ) -> Element? {
    let controls = elements(window, kAXChildrenAttribute)
    guard controls != nonTabs else { return nil }
    if nonTabs != nil { updateNonTabs(nil) }
    guard let controls else { return nil }
    // Reuse the button and owner checks only while the bar is still a direct tab group.
    if let cachedBar, controls.contains(cachedBar) {
      guard let role = string(cachedBar, kAXRoleAttribute), role != kAXUnknownRole else {
        return nil
      }
      if role == kAXTabGroupRole { return cachedBar }
    }
    var bar: Element?
    for control in controls {
      guard let role = string(control, kAXRoleAttribute), role != kAXUnknownRole else { return nil }
      if role == kAXTabGroupRole {
        guard bar == nil else { return nil }
        bar = control
      }
    }
    guard let bar else {
      updateNonTabs(controls)
      return nil
    }
    guard let buttons = elements(bar, kAXChildrenAttribute) else { return nil }
    var first: Element?
    for button in buttons where string(button, kAXSubroleAttribute) == "AXTabButton" {
      guard string(button, kAXRoleAttribute) == kAXRadioButtonRole else { return nil }
      if let first, first != button {
        // NSTabView exposes the same tab buttons, but its contents are the selected page.
        guard let contents = elements(bar, kAXContentsAttribute),
          contents.contains(first), contents.contains(button), belongs(bar)
        else { return nil }
        return bar
      }
      first = button
    }
    return nil
  }
}
