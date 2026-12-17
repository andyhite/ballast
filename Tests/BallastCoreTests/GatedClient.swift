import BallastCore
import CoreGraphics

/// Scripted clients model each operation as one request.
struct GatedClient<Base: FrameClient>: FrameClient {
  let base: Base
  let gate: OwnerGate

  init(_ base: Base, gate: OwnerGate) {
    self.base = base
    self.gate = gate
  }

  func isAvailable(_ pid: Int32) -> Bool { gate.isAvailable(pid) }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    gate.ask(window.pid) { base.frame(of: window) }
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    gate.ask(window.pid) { base.setFrame(target, current: current, of: window) }
  }
}

extension GatedClient: ConcealClient where Base: ConcealClient {
  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    gate.ask(window.pid) { base.isMinimized(window) }
  }

  func unminimize(_ window: WindowID) -> Result<Void, FrameError> {
    gate.ask(window.pid) { base.unminimize(window) }
  }
}
