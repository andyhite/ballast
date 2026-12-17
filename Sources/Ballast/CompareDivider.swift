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

  private let handle: DividerView

  init(split: CompareSplit, primaryHeight: CGFloat, resize: @escaping (CGFloat) -> Void) {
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
    didSet {
      // Preserve in-flight motion, but discard overshoot past a newly learned minimum.
      if grabOffset == nil || !split.dividerXRange.contains(requestedX) {
        requestedX = split.dividerX
      }
      setAccessibilityValue(split.leftPercent)
    }
  }
  private let resize: (CGFloat) -> Void
  private var grabOffset: CGFloat?
  /// Where the divider will be once every delta already sent has been applied.
  private var requestedX: CGFloat

  init(split: CompareSplit, resize: @escaping (CGFloat) -> Void) {
    self.split = split
    self.resize = resize
    requestedX = split.dividerX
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
    grabOffset = nil
  }

  func beginDrag(atScreenX x: CGFloat) {
    grabOffset = x - split.dividerX
    requestedX = split.dividerX
  }

  /// Sends the movement still owed to reach the mouse, clamped to where the divider can go.
  func drag(toScreenX x: CGFloat) {
    guard let grabOffset else { return }
    move(to: x - grabOffset)
  }

  private func move(to wanted: CGFloat) {
    let range = split.dividerXRange
    let target = min(max(wanted, range.lowerBound), range.upperBound)
    let delta = (target - requestedX).rounded()
    guard delta != 0 else { return }
    requestedX += delta
    resize(delta)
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
    move(to: requestedX + delta)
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
