import ApplicationServices
import Foundation

private let windowRoles = [kAXRoleAttribute, kAXSubroleAttribute]

extension OwnerGate {
  /// A failed or malformed AXWindows reply is not an explicit empty listing.
  package func windowList<Element>(
    _ pid: Int32, copy: (inout CFTypeRef?) -> AXError
  ) -> (AXError, [Element]?) {
    var value: CFTypeRef?
    let result = askAX(pid, category: .list) { copy(&value) }
    return (result, result == .success ? value as? [Element] : nil)
  }

  /// A window can lose a previously valid subrole. Read both fields live, in one message.
  package func windowCandidate(
    _ id: WindowID,
    copy: (CFArray, AXCopyMultipleAttributeOptions, inout CFArray?) -> AXError,
    attribute: (String) -> String?
  ) -> WindowCandidate {
    var found: CFArray?
    let error = askAX(id.pid) { copy(windowRoles as CFArray, .stopOnError, &found) }
    guard error != .cannotComplete else {
      return WindowCandidate(id: id, role: nil, subrole: nil)
    }
    // A partial reply can still identify a definite exclusion. Retry only missing fields.
    let values = found as NSArray?
    let count = values?.count ?? 0
    let role = (1...2).contains(count) ? values?[0] as? String : nil
    let subrole = count == 2 ? values?[1] as? String : nil
    return WindowCandidate(
      id: id, role: role ?? attribute(kAXRoleAttribute),
      subrole: subrole ?? attribute(kAXSubroleAttribute))
  }
}
