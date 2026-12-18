import ApplicationServices
import Foundation

private let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute]

private func decode(
  _ raw: CFTypeRef?, _ type: AXValueType, _ out: UnsafeMutableRawPointer
) -> AXError {
  guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return .noValue }
  let value = raw as! AXValue
  let actual = AXValueGetType(value)
  if actual == .axError {
    var error = AXError.success
    guard AXValueGetValue(value, actual, &error), error != .success else { return .noValue }
    return error
  }
  return actual == type && AXValueGetValue(value, type, out) ? .success : .noValue
}

extension OwnerGate {
  package func readFrame(
    _ pid: Int32,
    copy: (CFArray, AXCopyMultipleAttributeOptions, inout CFArray?) -> AXError,
    attribute: (String, inout CFTypeRef?) -> AXError
  ) -> Result<CGRect, FrameError> {
    var origin = CGPoint.zero
    var size = CGSize.zero
    let batch = askAX(pid, category: .frameRead) {
      var reply: CFArray?
      let status = copy(frameAttributes as CFArray, [], &reply)
      guard let values = reply as NSArray? else { return status == .success ? .noValue : status }
      // A timeout in either slot must reach the gate even if the other slot is malformed.
      let position = values.count > 0 ? decode(values[0] as CFTypeRef, .cgPoint, &origin) : .noValue
      let extent = values.count > 1 ? decode(values[1] as CFTypeRef, .cgSize, &size) : .noValue
      if position == .cannotComplete || extent == .cannotComplete { return .cannotComplete }
      guard status == .success else { return status }
      guard values.count == 2 else { return .noValue }
      return position == .success ? extent : position
    }

    func read(_ name: String, _ type: AXValueType, _ out: UnsafeMutableRawPointer) -> AXError {
      askAX(pid, category: .frameRead) {
        var value: CFTypeRef?
        let status = attribute(name, &value)
        return status == .success ? decode(value, type, out) : status
      }
    }

    switch batch {
    case .success: break
    case .notImplemented, .attributeUnsupported, .illegalArgument, .failure:
      // Some owners only support single reads. Never reuse half of the bulk reply.
      let position = read(kAXPositionAttribute, .cgPoint, &origin)
      guard position == .success else { return .failure(FrameError(position)) }
      let extent = read(kAXSizeAttribute, .cgSize, &size)
      guard extent == .success else { return .failure(FrameError(extent)) }
    default: return .failure(FrameError(batch))
    }
    guard origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
      size.width >= 0, size.height >= 0
    else { return .failure(.rejected) }
    return .success(CGRect(origin: origin, size: size))
  }

  package func writeFrame(
    _ pid: Int32, target: CGRect, current: CGRect, epoch: DisplayEpoch,
    set: (String, AXValue) -> AXError
  ) -> Result<Void, FrameError> {
    func write(_ name: String, _ value: AXValue) -> Result<Void, FrameError> {
      // A blocking AX call can span a display notification.
      guard !epoch.settling else { return .failure(.rejected) }
      return send(pid, category: .frameWrite) { set(name, value) }
    }

    guard target != current else { return .success(()) }
    var origin = target.origin
    let position = AXValueCreate(.cgPoint, &origin)!
    // Move to the destination display before sizing, then correct any resize drift.
    if origin != current.origin {
      let result = write(kAXPositionAttribute, position)
      guard case .success = result else { return result }
    }
    guard target.size != current.size else { return .success(()) }
    var size = target.size
    return write(kAXSizeAttribute, AXValueCreate(.cgSize, &size)!).flatMap {
      write(kAXPositionAttribute, position)
    }
  }
}
