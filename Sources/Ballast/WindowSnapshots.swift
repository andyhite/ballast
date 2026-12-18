import BallastCore
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Synchronization
import os

/// One slide owns one batch. Resolve native tab hosts on the AX worker; only the
/// frozen IDs and geometry go to the capture queue.
@MainActor
final class WindowSnapshots {
  private var waiting: [WindowID: (CGImage) -> Void] = [:]
  private nonisolated static let log = Logger(
    subsystem: AppIdentity.bundleIdentifier, category: "snapshots")

  private nonisolated let windows: [WindowFrame]
  private nonisolated let owners: Mutex<[WindowID: WindowID]>

  nonisolated init?(_ windows: [WindowFrame], target: (WindowID) -> WindowID?) {
    var hosts: [WindowID: WindowID] = [:]
    for frame in windows.prefix(Self.maxWindows) { hosts[frame.window] = target(frame.window) }
    guard !hosts.isEmpty else { return nil }
    self.windows = windows
    owners = Mutex(hosts)
  }

  nonisolated func cancel() {
    owners.withLock { $0.removeAll() }
  }

  /// A listing gap, retarget or recycled number invalidates the old request permanently.
  nonisolated func revalidate(_ pid: Int32, target: (WindowID) -> WindowID?) {
    owners.withLock { hosts in
      for (id, host) in hosts where id.pid == pid && target(id) != host {
        hosts[id] = nil
      }
    }
  }

  private nonisolated func owner(_ id: WindowID) -> WindowID? {
    owners.withLock { $0[id] }
  }

  func whenReady(_ id: WindowID, update: @escaping (CGImage) -> Void) {
    if owner(id) != nil { waiting[id] = update }
  }

  /// An interrupted slide can lose proxies between worker routing and AppKit installation.
  func discardUninstalledWindows() {
    guard waiting.count < windows.count else { return }
    owners.withLock { hosts in
      for frame in windows where waiting[frame.window] == nil {
        hosts[frame.window] = nil
      }
    }
  }

  func receive(_ image: CGImage, for id: WindowID, from physical: WindowID) {
    guard owner(id) == physical else { return }
    waiting.removeValue(forKey: id)?(image)
  }

  private nonisolated static let maxSide: CGFloat = 2048
  nonisolated static let maxWindows = 8
  private nonisolated static let maxBytes = 64 * 1024 * 1024

  typealias Capture = (WindowID, CGSize, @escaping @Sendable (CGImage?) -> Void) -> Void

  struct Source: Sendable {
    let queue: DispatchQueue
    let available: DispatchSemaphore
    let preflight: @Sendable () -> Bool
    let shareable: @Sendable (WindowID) -> Bool
    let discover: @Sendable (@escaping @Sendable (Capture?) -> Void) -> Void

    static let system = Source(
      queue: .global(qos: .userInitiated), available: DispatchSemaphore(value: 1),
      preflight: CGPreflightScreenCaptureAccess, shareable: WindowSnapshots.shareable,
      discover: WindowSnapshots.discover)
  }

  private nonisolated static func discover(_ found: @escaping @Sendable (Capture?) -> Void) {
    SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) {
      content, error in
      guard let content else {
        log.error("Window discovery failed: \((error as NSError?)?.code ?? 0)")
        return found(nil)
      }
      found { physical, size, reply in
        guard let window = match(physical, in: content) else { return reply(nil) }
        SCScreenshotManager.captureImage(
          contentFilter: SCContentFilter(desktopIndependentWindow: window),
          configuration: configuration(size)
        ) { image, error in
          if image == nil { log.error("Window capture failed: \((error as NSError?)?.code ?? 0)") }
          reply(image)
        }
      }
    }
  }

  /// Called only after the icon mask is installed. Never block the AX worker or AppKit.
  nonisolated func start(using source: Source) {
    guard source.available.wait(timeout: .now()) == .success else { return }
    let group = DispatchGroup()
    group.enter()
    Self.releaseWhenFinished(
      group, available: source.available, deadline: .now() + 2, queue: source.queue)
    source.queue.async { [weak self] in
      guard let self, source.preflight() else { return group.leave() }
      let wanted = Self.slides(windows, target: owner, shareable: source.shareable)
      // A sharing lookup can outlast the slide or an opt-out, even for an earlier candidate.
      guard wanted.contains(where: { owner($0.logical) == $0.physical }) else {
        return group.leave()
      }
      source.discover { [weak self] capture in
        defer { group.leave() }
        guard let capture, source.preflight() else { return }
        for (id, physical, size) in wanted {
          guard self?.owner(id) == physical, source.shareable(physical),
            self?.owner(id) == physical
          else { continue }
          group.enter()
          capture(physical, size) { [weak self] image in
            defer { group.leave() }
            guard let image, self?.owner(id) == physical, source.preflight(),
              source.shareable(physical)
            else { return }
            DispatchQueue.main.async { [weak self] in
              self?.receive(image, for: id, from: physical)
            }
          }
        }
      }
    }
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
