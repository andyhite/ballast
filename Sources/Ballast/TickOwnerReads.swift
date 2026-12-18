import ApplicationServices
import BallastCore
import Foundation

/// Scoped to one synchronous motion tick. Never carry an answer past an unverified change.
final class TickOwnerReads {
  private var hidden: [Int32: Bool] = [:]
  fileprivate var enhancedOff: Set<Int32> = []

  func isHidden(_ pid: Int32, read: () -> Bool?) -> Bool {
    if let known = hidden[pid] { return known }
    guard let answer = read() else { return false }
    hidden[pid] = answer
    return answer
  }

  func forget(_ pid: Int32) {
    hidden[pid] = nil
    enhancedOff.remove(pid)
  }
}

extension OwnerGate {
  func writeWindowFrame(
    _ pid: Int32, target: CGRect, current: CGRect, epoch: DisplayEpoch, reads: TickOwnerReads?,
    readEnhanced: () -> Result<Bool?, FrameError>, setEnhanced: (Bool) -> AXError,
    set: (String, AXValue) -> AXError
  ) -> Result<Void, FrameError> {
    func write() -> Result<Void, FrameError> {
      let result = writeFrame(pid, target: target, current: current, epoch: epoch, set: set)
      if case .failure = result { reads?.forget(pid) }
      return result
    }
    if reads?.enhancedOff.contains(pid) == true { return write() }
    switch readEnhanced() {
    case .failure(.unresponsive): return .failure(.unresponsive)
    case .success(true):
      // The paired restore is best effort, not proof of the owner's new state.
      reads?.forget(pid)
      return withoutEnhancedUI(pid, set: setEnhanced, write: write)
    case .success(false): reads?.enhancedOff.insert(pid)
    case .success(nil), .failure(.rejected): break
    }
    return write()
  }
}
