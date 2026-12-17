import AppKit
import BallastCore
import Observation

/// The icon is ready before any capture starts. Observe `thumbnail` for upgrades.
@MainActor @Observable
final class WindowPreview {
  let icon: NSImage?
  fileprivate(set) var thumbnail: CGImage?
  fileprivate let name: WindowName?
  @ObservationIgnored fileprivate(set) var task: Task<Void, Never>?

  fileprivate init(_ window: WindowSummary) {
    name = window.name
    icon =
      NSRunningApplication(processIdentifier: window.id.pid)?.icon
      ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
  }

  fileprivate func clear() {
    task?.cancel()
    task = nil
    thumbnail = nil
  }
}

/// Request visible rows only. Keep one source across presentations and dismiss it on close.
@MainActor
final class WindowPreviews {
  let allowed: () -> Bool
  private let currentName: (WindowID) -> WindowName?
  typealias Capture = @MainActor (WindowID) async -> CGImage?
  private let canShare: @MainActor (WindowID) async -> Bool
  private let discover: @MainActor () async -> Capture?
  private var discovery: Task<Capture?, Never>?
  private var rows: [WindowID: WindowPreview] = [:]
  private var pending: [WindowID] = []
  private var running = 0

  init(
    enabled: @escaping () -> Bool, currentName: @escaping (WindowID) -> WindowName?,
    preflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
    canShare: @escaping @MainActor (WindowID) async -> Bool = WindowSnapshots.canCaptureThumbnail,
    discover: @escaping @MainActor () async -> Capture? = {
      guard let batch = await WindowSnapshots.Thumbnails() else { return nil }
      return { await batch.capture($0) }
    }
  ) {
    allowed = { enabled() && preflight() }
    self.currentName = currentName
    self.canShare = canShare
    self.discover = discover
  }

  func preview(for window: WindowSummary) -> WindowPreview {
    guard allowed() else {
      dismiss()
      return WindowPreview(window)
    }
    let id = window.id
    guard let name = window.name, name.window == id, currentName(id) == name else {
      return WindowPreview(window)
    }
    if let row = rows[id] {
      if row.name == name { return row }
      discard(row)
    }
    let row = WindowPreview(window)
    rows[id] = row
    guard name.target != nil else { return row }  // Tab listing gap: icon only.
    pending.append(id)
    startNext()
    return row
  }

  /// A disappearing row must not evict a newer one with the same number.
  func discard(_ row: WindowPreview) {
    guard let id = row.name?.window, rows[id] === row else { return }
    rows[id] = nil
    pending.removeAll { $0 == id }
    row.clear()
  }

  func refresh() {
    guard !rows.isEmpty else { return }
    guard allowed() else { return dismiss() }
    for (id, row) in rows where currentName(id) != row.name { discard(row) }
  }

  func dismiss() {
    discovery?.cancel()
    discovery = nil
    pending.removeAll()
    for row in rows.values { row.clear() }
    rows.removeAll()
  }

  /// Cache the in-flight lookup as well as its result, even when discovery fails.
  private func thumbnails() async -> Capture? {
    if let discovery { return await discovery.value }
    let task = Task { [discover] in
      Task.isCancelled ? nil : await discover()
    }
    discovery = task
    return await task.value
  }

  private func startNext() {
    // A cancelled system request still occupies its slot until ScreenCaptureKit replies.
    while running < 2, let id = pending.popLast(), let row = rows[id] {
      guard let target = row.name?.target else { continue }
      running += 1
      row.task = Task { [weak self, weak row, canShare] in
        defer {
          row?.task = nil
          self?.running -= 1
          self?.startNext()
        }
        guard !Task.isCancelled, let row, self?.canCapture(row, id: id) == true else { return }
        var image: CGImage?
        if await canShare(target), !Task.isCancelled, let capture = await self?.thumbnails(),
          !Task.isCancelled, self?.canCapture(row, id: id) == true
        {
          image = await capture(target)
        }
        guard !Task.isCancelled, self?.canCapture(row, id: id) == true else { return }
        if let image, WindowSnapshots.usable(image) { row.thumbnail = image }
      }
    }
  }

  private func canCapture(_ row: WindowPreview, id: WindowID) -> Bool {
    guard allowed() else {
      dismiss()
      return false
    }
    guard currentName(id) == row.name else {
      discard(row)
      return false
    }
    return rows[id] === row
  }
}
