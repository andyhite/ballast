import CoreGraphics

/// Fractions of the whole usable work area, never of a nested split or group.
public struct WindowAnchor: Equatable, Sendable {
  public let width: CGFloat?
  public let height: CGFloat?

  public struct Axes: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let width = Self(rawValue: 1)
    public static let height = Self(rawValue: 2)
  }

  public enum Change: Sendable {
    /// Select the desired axes. An empty selection removes the anchor.
    case preserve(Axes)
    /// Only for the initiating window and axes of a committed manual resize.
    case resized(Axes)
  }

  public var axes: Axes {
    var result: Axes = []
    if width != nil { result.insert(.width) }
    if height != nil { result.insert(.height) }
    return result
  }
}

extension LayoutInput {
  /// A shared span has one request, even when different members supply each dimension.
  public func anchor(for windows: some Sequence<WindowID>) -> WindowAnchor? {
    guard !anchors.isEmpty else { return nil }
    var width: CGFloat?
    var height: CGFloat?
    for window in windows {
      guard let anchor = anchors[tileID(for: window)] else { continue }
      if let w = anchor.width, w > width ?? 0 { width = w }
      if let h = anchor.height, h > height ?? 0 { height = h }
    }
    guard width != nil || height != nil else { return nil }
    return WindowAnchor(width: width, height: height)
  }
}

/// Keep the denominator with the committed frames, not the next display configuration.
struct AnchorArea: Sendable {
  let screen: UInt32
  let size: CGSize
  let layout: LayoutName
  let revealedOverflow: WindowID?
}

extension SpaceSession {
  @discardableResult
  public mutating func updateAnchor(
    of name: WindowName, change: WindowAnchor.Change, tracker: some WindowTracking
  ) -> Bool {
    let window = name.window
    guard tracker.name(of: window)?.lifetime == name.lifetime,
      let id = model.spaceID(containing: window)
    else { return false }
    let old = anchors[window]
    let existing = old?.axes ?? []
    let desired: WindowAnchor.Axes
    var capture: WindowAnchor.Axes
    switch change {
    case .preserve(let axes):
      desired = axes
      capture = axes.subtracting(existing)
    case .resized(let changed):
      desired = existing
      capture = changed.intersection(existing)
      if anchorAreas[id]?.layout == .scrolling { capture.remove(.height) }
    }

    var width = desired.contains(.width) ? old?.width : nil
    var height = desired.contains(.height) ? old?.height : nil
    if !capture.isEmpty {
      guard let area = anchorAreas[id], isShown(id), setup.current?.display(of: id) == area.screen,
        area.revealedOverflow != window, !reservesLayout(id), !isComparing(window),
        model.space(id)?.floating.contains(window) == false,
        concealer.concealed[window] == nil, tracker.isPresent(window),
        let frame = placedFrames[id]?.first(where: { $0.window == window })?.frame,
        area.size.width > 0, area.size.height > 0, area.size.width.isFinite,
        area.size.height.isFinite, frame.width > 0, frame.height > 0,
        frame.width <= area.size.width, frame.height <= area.size.height
      else { return false }
      if capture.contains(.width) { width = frame.width / area.size.width }
      if capture.contains(.height) { height = frame.height / area.size.height }
    }
    let updated = desired.isEmpty ? nil : WindowAnchor(width: width, height: height)
    guard updated != old else { return false }
    anchors[window] = updated
    return true
  }
}
