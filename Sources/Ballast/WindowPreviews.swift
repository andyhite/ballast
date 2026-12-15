import AppKit
import BallastCore
import Observation

/// The icon and label are ready before any capture starts. Observe `thumbnail` for upgrades.
@MainActor @Observable
final class WindowPreview {
  let icon: NSImage?
  let label: String
  fileprivate(set) var thumbnail: CGImage?
  fileprivate let name: WindowName?
  @ObservationIgnored fileprivate(set) var task: Task<Void, Never>?

  fileprivate init(_ window: WindowSummary) {
    name = window.name
    label = window.label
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
  private let capture: @MainActor (WindowID) async -> CGImage?
  private var rows: [WindowID: WindowPreview] = [:]
  private var pending: [WindowID] = []
  private var running = 0

  init(
    enabled: @escaping () -> Bool, currentName: @escaping (WindowID) -> WindowName?,
    preflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
    capture: @escaping @MainActor (WindowID) async -> CGImage? = {
      await WindowSnapshots.thumbnail(for: $0)
    }
  ) {
    allowed = { enabled() && preflight() }
    self.currentName = currentName
    self.capture = capture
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
      if row.name == name && row.label == window.label { return row }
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
    pending.removeAll()
    for row in rows.values { row.clear() }
    rows.removeAll()
  }

  private func startNext() {
    // A cancelled system request still occupies its slot until ScreenCaptureKit replies.
    while running < 2, let id = pending.popLast(), let row = rows[id] {
      guard let target = row.name?.target else { continue }
      running += 1
      row.task = Task { [weak self, weak row, capture] in
        defer {
          self?.running -= 1
          self?.startNext()
        }
        guard !Task.isCancelled, let row, self?.canCapture(row, id: id) == true else { return }
        let image = await capture(target)
        guard !Task.isCancelled, self?.canCapture(row, id: id) == true else { return }
        row.task = nil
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
