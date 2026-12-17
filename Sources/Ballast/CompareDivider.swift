import AppKit
import BallastCore

/// A draggable handle over the gap between two compared windows. It reports horizontal
/// deltas; the owner applies them to the `CompareSplit` and calls `update` with the result.
/// Positions come from screen coordinates, so the drag stays correct while the panel
/// itself moves asynchronously beneath the mouse.
@MainActor
final class CompareDivider: NSPanel {
  /// Wide enough to grab when the gap is zero; it overlaps the panes' edges only by this much.
  static let minimumWidth: CGFloat = 8
  static let step: CGFloat = 20
  typealias Completion = @MainActor @Sendable (CompareSplit) -> Void
  typealias Resize = (CGFloat, Completion?) -> Void

  private let handle: DividerView

  init(split: CompareSplit, primaryHeight: CGFloat, resize: @escaping Resize) {
    handle = DividerView(split: split, resize: resize)
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    isReleasedWhenClosed = false
    isExcludedFromWindowsMenu = true
    hidesOnDeactivate = false
    animationBehavior = .none
    contentView = handle
    update(split: split, primaryHeight: primaryHeight)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  func update(split: CompareSplit, primaryHeight: CGFloat) {
    handle.split = split
    setFrame(Self.frame(for: split, primaryHeight: primaryHeight), display: true)
    handle.needsDisplay = true
  }

  static func frame(for split: CompareSplit, primaryHeight: CGFloat) -> CGRect {
    let gap = split.dividerFrame
    let width = max(gap.width, minimumWidth)
    let ax = CGRect(x: split.dividerX - width / 2, y: gap.minY, width: width, height: gap.height)
    return ScreenArea.flip(ax, primaryHeight)
  }
}

extension CompareSplit {
  fileprivate var leftPercent: String { "\(Int((leftShare * 100).rounded()))%" }
}

final class DividerView: NSView {
  var split: CompareSplit {
    didSet { setAccessibilityValue(split.leftPercent) }
  }
  private let resize: CompareDivider.Resize
  private var grab: (pointer: CGFloat, divider: CGFloat)?

  // Only the queued request owns this target. Dropping it without a reply frees the next drag.
  @MainActor private final class PendingDrag {
    var targetX: CGFloat?
  }
  private weak var pending: PendingDrag?

  init(split: CompareSplit, resize: @escaping CompareDivider.Resize) {
    self.split = split
    self.resize = resize
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.splitter)
    setAccessibilityLabel("Compare divider")
    setAccessibilityValue(split.leftPercent)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .resizeLeftRight)
  }

  override func mouseDown(with event: NSEvent) {
    beginDrag(atScreenX: NSEvent.mouseLocation.x)
  }

  override func mouseDragged(with event: NSEvent) {
    drag(toScreenX: NSEvent.mouseLocation.x)
  }

  override func mouseUp(with event: NSEvent) {
    endDrag(atScreenX: NSEvent.mouseLocation.x)
  }

  func beginDrag(atScreenX x: CGFloat) {
    grab = (x, split.dividerX)
  }

  func endDrag(atScreenX x: CGFloat) {
    drag(toScreenX: x)
    grab = nil
  }

  func drag(toScreenX x: CGFloat) {
    guard let grab else { return }
    let target = grab.divider + (x - grab.pointer).rounded()
    if let pending {
      pending.targetX = target
    } else {
      move(to: target)
    }
  }

  private func move(to wanted: CGFloat) {
    let range = split.dividerXRange
    let target = min(max(wanted, range.lowerBound), range.upperBound)
    let delta = (target - split.dividerX).rounded()
    guard delta != 0 else { return }
    let request = PendingDrag()
    pending = request
    resize(delta) { [weak self] applied in
      guard let self else { return }
      self.pending = nil
      self.split = applied
      if let x = request.targetX { self.move(to: x) }
    }
  }

  override func accessibilityPerformIncrement() -> Bool {
    nudge(CompareDivider.step)
  }

  override func accessibilityPerformDecrement() -> Bool {
    nudge(-CompareDivider.step)
  }

  private func nudge(_ delta: CGFloat) -> Bool {
    let range = split.dividerXRange
    guard range.lowerBound < range.upperBound else { return false }
    resize(delta, nil)
    return true
  }

  override func draw(_ dirtyRect: NSRect) {
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let thickness: CGFloat = contrast ? 4 : 2
    let line = NSRect(
      x: (bounds.width - thickness) / 2, y: 0, width: thickness, height: bounds.height)
    if contrast {
      NSColor.windowBackgroundColor.setFill()
      line.insetBy(dx: -1, dy: 0).fill()
      NSColor.labelColor.setFill()
    } else {
      NSColor.labelColor.withAlphaComponent(0.45).setFill()
    }
    line.fill()
  }
}
