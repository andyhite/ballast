import BallastCore
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Synchronization

/// Optional window pictures for proxy animations. Best effort: anything missing means the
/// caller animates app-icon plates instead.
enum WindowSnapshots {
  private static let deadline: TimeInterval = 0.05
  private static let maxSide: CGFloat = 2048
  private static let maxWindows = 8
  private static let maxBytes = 64 * 1024 * 1024
  private static let available = DispatchSemaphore(value: 1)

  /// Blocks the calling thread for at most ~50ms; call only from the AX worker, never the
  /// main thread. Never requests Screen Recording access.
  static func capture(_ windows: [WindowFrame], enabled: Bool) -> [WindowID: CGImage] {
    guard enabled, !windows.isEmpty, CGPreflightScreenCaptureAccess(),
      available.wait(timeout: .now()) == .success
    else { return [:] }
    let end = DispatchTime.now() + deadline

    // Budget memory up front so work stops at the cap rather than after the fact.
    var wanted: [(WindowFrame, CGSize)] = []
    var bytes = 0
    for window in windows.prefix(maxWindows) {
      let size = pixelSize(window.frame.size)
      let cost = Int(size.width) * Int(size.height) * 4
      guard cost > 0, bytes + cost <= maxBytes else { continue }
      bytes += cost
      wanted.append((window, size))
    }
    let images = Mutex<[WindowID: CGImage]>([:])
    let group = DispatchGroup()
    group.enter()
    SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) {
      [wanted] content, _ in
      defer { group.leave() }
      guard let content, DispatchTime.now() < end else { return }
      for (frame, size) in wanted {
        let id = frame.window
        guard
          let window = content.windows.first(where: {
            Int($0.windowID) == id.number && $0.owningApplication?.processID == id.pid
          })
        else { continue }
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        group.enter()
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
          defer { group.leave() }
          guard let image, DispatchTime.now() < end else { return }
          images.withLock { $0[id] = image }
        }
      }
    }
    // If a capture stalls, subsequent switches use plates instead of piling up requests.
    group.notify(queue: .global()) { available.signal() }
    _ = group.wait(timeout: end)
    return images.withLock { result in
      defer { result = [:] }
      return result
    }
  }

  private static func pixelSize(_ size: CGSize) -> CGSize {
    guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else {
      return .zero
    }
    let scale = min(1, maxSide / max(size.width, size.height))
    return CGSize(
      width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up))
  }
}
