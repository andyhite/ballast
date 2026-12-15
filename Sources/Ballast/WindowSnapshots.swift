import BallastCore
import CoreGraphics
import Foundation
import ScreenCaptureKit
import os

/// One slide owns one batch. Stop waiting after 50 ms, not accepting images: later
/// ScreenCaptureKit replies can still reach a moving layer until its slide ends.
@MainActor
final class WindowSnapshots {
  private var ready: [WindowID: CGImage] = [:]
  private var waiting: [WindowID: (CGImage) -> Void] = [:]
  private nonisolated static let log = Logger(
    subsystem: AppIdentity.bundleIdentifier, category: "snapshots")

  nonisolated init() {}

  func receive(_ image: CGImage, for id: WindowID) {
    if let update = waiting.removeValue(forKey: id) {
      update(image)
    } else {
      ready[id] = image
    }
  }

  func image(for id: WindowID, whenReady update: @escaping (CGImage) -> Void) -> CGImage? {
    if let image = ready.removeValue(forKey: id) { return image }
    waiting[id] = update
    return nil
  }

  private nonisolated static let waitBudget: TimeInterval = 0.05
  private nonisolated static let maxSide: CGFloat = 2048
  private nonisolated static let maxWindows = 8
  private nonisolated static let maxBytes = 64 * 1024 * 1024
  private nonisolated static let available = DispatchSemaphore(value: 1)

  /// Blocks the calling thread for at most ~50ms; call only from the AX worker, never the
  /// main thread. Never requests Screen Recording access.
  nonisolated static func capture(_ windows: [WindowFrame], enabled: Bool) -> WindowSnapshots? {
    guard enabled, !windows.isEmpty, CGPreflightScreenCaptureAccess(),
      available.wait(timeout: .now()) == .success
    else { return nil }
    let end = DispatchTime.now() + waitBudget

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
    let batch = WindowSnapshots()
    let group = DispatchGroup()
    group.enter()
    SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) {
      [weak batch, wanted] content, error in
      defer { group.leave() }
      guard let content else {
        log.error("Window discovery failed: \((error as NSError?)?.code ?? 0)")
        return
      }
      for (frame, size) in wanted {
        guard batch != nil else { return }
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
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
          [weak batch] image, error in
          defer { group.leave() }
          guard let image else {
            log.error("Window capture failed: \((error as NSError?)?.code ?? 0)")
            return
          }
          DispatchQueue.main.async { [weak batch] in batch?.receive(image, for: id) }
        }
      }
    }
    // If a capture stalls, subsequent switches use plates instead of piling up requests.
    group.notify(queue: .global()) { available.signal() }
    _ = group.wait(timeout: end)
    return batch
  }

  private nonisolated static func pixelSize(_ size: CGSize) -> CGSize {
    guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else {
      return .zero
    }
    let scale = min(1, maxSide / max(size.width, size.height))
    return CGSize(
      width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up))
  }
}
