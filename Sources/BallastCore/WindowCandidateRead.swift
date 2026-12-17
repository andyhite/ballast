import ApplicationServices
import Foundation

private let windowRoles = [kAXRoleAttribute, kAXSubroleAttribute]

extension OwnerGate {
  /// A window can lose a previously valid subrole. Read both fields live, in one message.
  package func windowCandidate(
    _ id: WindowID,
    copy: (CFArray, AXCopyMultipleAttributeOptions, inout CFArray?) -> AXError,
    attribute: (String) -> String?
  ) -> WindowCandidate {
    let batch: Result<CFArray?, FrameError> = ask(id.pid) {
      var values: CFArray?
      let error = copy(windowRoles as CFArray, .stopOnError, &values)
      return error == .cannotComplete ? .failure(.unresponsive) : .success(values)
    }
    guard case .success(let found) = batch else {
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
