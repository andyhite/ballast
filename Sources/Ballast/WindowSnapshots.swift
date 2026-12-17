import BallastCore
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Synchronization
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
  nonisolated static func capture(
    _ windows: [WindowFrame], enabled: Bool, target: (WindowID) -> WindowID?
  ) -> WindowSnapshots? {
    guard enabled, !windows.isEmpty, CGPreflightScreenCaptureAccess(),
      available.wait(timeout: .now()) == .success
    else { return nil }
    let end = DispatchTime.now() + waitBudget

    let wanted = slides(windows, target: target, shareable: shareable)
    let batch = WindowSnapshots()
    let group = DispatchGroup()
    group.enter()
    releaseWhenFinished(group, available: available, deadline: .now() + 2)
    SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) {
      [weak batch, wanted] content, error in
      defer { group.leave() }
      guard let content else {
        log.error("Window discovery failed: \((error as NSError?)?.code ?? 0)")
        return
      }
      for (id, physical, size) in wanted {
        guard batch != nil else { return }
        guard let window = match(physical, in: content), shareable(physical) else { continue }
        let config = configuration(size)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        group.enter()
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
          [weak batch] image, error in
          defer { group.leave() }
          guard let image else {
            log.error("Window capture failed: \((error as NSError?)?.code ?? 0)")
            return
          }
          guard shareable(physical) else { return }
          DispatchQueue.main.async { [weak batch] in batch?.receive(image, for: id) }
        }
      }
    }
    _ = group.wait(timeout: end)
    return batch
  }

  /// Discovery and individual screenshots can both stall. Late callbacks still balance
  /// the group, but must not release a second permit while another batch is running.
  nonisolated static func releaseWhenFinished(
    _ group: DispatchGroup, available: DispatchSemaphore, deadline: DispatchTime,
    queue: DispatchQueue = .global()
  ) {
    let released = Atomic(false)
    group.notify(queue: queue) {
      if !released.exchange(true, ordering: .relaxed) { available.signal() }
    }
    queue.asyncAfter(deadline: deadline) {
      guard !released.exchange(true, ordering: .relaxed) else { return }
      log.error("Window snapshot capture timed out; allowing another batch")
      available.signal()
    }
  }

  private nonisolated static func match(_ id: WindowID, in content: SCShareableContent) -> SCWindow?
  {
    content.windows.first {
      Int($0.windowID) == id.number && $0.owningApplication?.processID == id.pid
    }
  }

  private nonisolated static func configuration(_ size: CGSize) -> SCStreamConfiguration {
    let config = SCStreamConfiguration()
    config.width = Int(size.width)
    config.height = Int(size.height)
    config.showsCursor = false
    config.ignoreShadowsSingleWindow = true
    return config
  }

  nonisolated static func pixelSize(_ size: CGSize, limit: CGFloat) -> CGSize {
    guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else {
      return .zero
    }
    let scale = min(1, limit / max(size.width, size.height))
    return CGSize(
      width: min(limit, (size.width * scale).rounded(.up)),
      height: min(limit, (size.height * scale).rounded(.up)))
  }
}

extension WindowSnapshots {
  /// Pure slide selection: first 8 windows, physical targets Overview may share, 64MB cap.
  nonisolated static func slides(
    _ windows: [WindowFrame], target: (WindowID) -> WindowID?, shareable: (WindowID) -> Bool
  ) -> [(logical: WindowID, physical: WindowID, size: CGSize)] {
    var wanted: [(logical: WindowID, physical: WindowID, size: CGSize)] = []
    var bytes = 0
    for window in windows.prefix(maxWindows) {
      guard let physical = target(window.window), shareable(physical) else { continue }
      let size = pixelSize(window.frame.size, limit: maxSide)
      let cost = Int(size.width) * Int(size.height) * 4
      guard cost > 0, bytes + cost <= maxBytes else { continue }
      bytes += cost
      wanted.append((window.window, physical, size))
    }
    return wanted
  }
}

extension WindowSnapshots {
  nonisolated static let thumbnailSide: CGFloat = 384

  /// ScreenCaptureKit can return pixels for windows that opted out of sharing.
  nonisolated static func canCaptureThumbnail(_ id: WindowID) async -> Bool {
    CGPreflightScreenCaptureAccess() && shareable(id)
  }

  /// Keep ScreenCaptureKit objects off the main actor and local to this presentation.
  actor Thumbnails {
    private let content: SCShareableContent

    init?() async {
      guard
        let content = try? await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: false)
      else { return nil }
      self.content = content
    }

    func capture(_ id: WindowID) async -> CGImage? {
      guard !Task.isCancelled, let window = match(id, in: content) else { return nil }
      let size = pixelSize(window.frame.size, limit: thumbnailSide)
      guard size != .zero, CGPreflightScreenCaptureAccess(), shareable(id),
        let image = try? await SCScreenshotManager.captureImage(
          contentFilter: SCContentFilter(desktopIndependentWindow: window),
          configuration: configuration(size)),
        !Task.isCancelled, shareable(id)
      else { return nil }
      return image
    }
  }

  private nonisolated static func shareable(_ id: WindowID) -> Bool {
    guard let number = CGWindowID(exactly: id.number),
      let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
      let entry = entries.first
    else { return false }
    return shareable(id, entry: entry)
  }

  nonisolated static func shareable(_ id: WindowID, entry: [String: Any]) -> Bool {
    guard entry[kCGWindowNumber as String] as? Int == id.number,
      entry[kCGWindowOwnerPID as String] as? Int32 == id.pid,
      let sharing = entry[kCGWindowSharingState as String] as? UInt32
    else { return false }
    return sharing == CGWindowSharingType.readOnly.rawValue
      || sharing == CGWindowSharingType.readWrite.rawValue
  }

  /// A successful screenshot can still be a transparent or solid privacy plate.
  nonisolated static func usable(_ image: CGImage) -> Bool {
    guard image.width <= Int(thumbnailSide), image.height <= Int(thumbnailSide),
      let sample = CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
      let pixels = sample.data?.assumingMemoryBound(to: UInt32.self)
    else { return false }
    let bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
    sample.setFillColor(gray: 0, alpha: 1)
    sample.fill(bounds)
    sample.draw(image, in: bounds)
    return withExtendedLifetime(sample) {
      (1..<256).contains { pixels[$0] != pixels[0] }
    }
  }
}
