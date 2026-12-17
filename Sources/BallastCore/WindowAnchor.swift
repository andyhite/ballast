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

  /// The window's own requests and the spans it received, in work-area points.
  public struct Outcome: Equatable, Sendable {
    public let width, height: LayoutGeometry.AnchorSpan?
  }

  func matches(_ outcome: Outcome, in area: CGSize) -> Bool {
    width.map { $0 * area.width } == outcome.width?.requested
      && height.map { $0 * area.height } == outcome.height?.requested
  }

  func outcome(
    in area: CGSize, frame: CGRect, width: LayoutGeometry.AnchorSpan? = nil,
    height: LayoutGeometry.AnchorSpan? = nil
  ) -> Outcome {
    func axis(
      _ fraction: CGFloat?, _ usable: CGFloat, _ origin: CGFloat, _ actual: CGFloat,
      _ span: LayoutGeometry.AnchorSpan?
    ) -> LayoutGeometry.AnchorSpan? {
      guard let fraction else { return nil }
      let requested = fraction * usable
      let constraint: LayoutGeometry.AnchorSpan.Constraint?
      if span == nil || span?.constraint == .suspended {
        constraint = .suspended
      } else if span?.requested == requested {
        constraint = span?.constraint
      } else {
        // Another member set the shared target. Compare against this member's own share.
        constraint = abs(actual - requested) < 1 ? nil : (actual < requested ? .shortage : .shared)
      }
      return .init(origin: origin, length: actual, requested: requested, constraint: constraint)
    }
    return Outcome(
      width: axis(self.width, area.width, frame.minX, frame.width, width),
      height: axis(self.height, area.height, frame.minY, frame.height, height))
  }
}

/// Only preferred shares belong on disk. A bad axis must not cost the other one.
struct SavedAnchor: Codable, Equatable, Sendable {
  let window: WindowKey
  let width: CGFloat?
  let height: CGFloat?

  var anchor: WindowAnchor { WindowAnchor(width: width, height: height) }

  init(window: WindowKey, anchor: WindowAnchor) {
    self.window = window
    width = anchor.width.flatMap { $0 > 0 && $0 <= 1 ? $0 : nil }
    height = anchor.height.flatMap { $0 > 0 && $0 <= 1 ? $0 : nil }
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      window: try c.decode(WindowKey.self, forKey: .window),
      anchor: WindowAnchor(
        width: try? c.decode(CGFloat.self, forKey: .width),
        height: try? c.decode(CGFloat.self, forKey: .height)))
  }
}

struct AnchorResize: Equatable, Sendable {
  let window: WindowID
  let axis: GridLayout.Axis
  let before, fraction: CGFloat

  func applying(to anchor: WindowAnchor) -> WindowAnchor {
    switch axis {
    case .columns:
      WindowAnchor(width: anchor.width.map { _ in fraction }, height: anchor.height)
    case .rows:
      WindowAnchor(width: anchor.width, height: anchor.height.map { _ in fraction })
    }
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
  let suspended: Bool
  let revealedOverflow: WindowID?
  var outcomes: [WindowID: WindowAnchor.Outcome]
}

extension SpaceSession {
  /// Read only committed placement, not a preview or a refused visibility switch.
  public func anchorOutcome(for window: WindowID) -> WindowAnchor.Outcome? {
    guard let anchor = anchors[window], let id = model.memberSpaceID(containing: window) else {
      return nil
    }
    // Compare borrows windows without committing over either home layout.
    if isComparing(window) {
      switch comparison.phase {
      case .picking(_, let split):
        return anchor.outcome(in: split.area.size, frame: split.left)
      case .active(let left, _, let split):
        return anchor.outcome(
          in: split.area.size, frame: window == left.window ? split.left : split.right)
      case .returning, .idle:
        return nil
      }
    }
    guard let area = anchorAreas[id], let outcome = area.outcomes[window],
      anchor.matches(outcome, in: area.size)
    else { return nil }
    return outcome
  }

  /// Only a committed tile can supply a new share. Never sample the app's parking frame.
  package func anchorSource(for window: WindowID, in id: SpaceID) -> (tile: CGSize, area: CGSize)? {
    guard let area = anchorAreas[id], !area.suspended, isShown(id),
      setup.current?.display(of: id) == area.screen,
      area.revealedOverflow != window, !reservesLayout(id), !isComparing(window),
      model.space(id)?.floating.contains(window) == false, concealer.concealed[window] == nil,
      let frame = placedFrames[id]?.first(where: { $0.window == window })?.frame,
      area.size.width > 0, area.size.height > 0, area.size.width.isFinite,
      area.size.height.isFinite, frame.width > 0, frame.height > 0,
      frame.width <= area.size.width, frame.height <= area.size.height
    else { return nil }
    return (frame.size, area.size)
  }

  @discardableResult
  public mutating func updateAnchor(
    of name: WindowName, change: WindowAnchor.Change, tracker: some WindowTracking
  ) -> Bool {
    let window = name.window
    guard tracker.name(of: window)?.lifetime == name.lifetime,
      let id = model.memberSpaceID(containing: window)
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
      guard tracker.isPresent(window), let source = anchorSource(for: window, in: id) else {
        return false
      }
      if capture.contains(.width) { width = source.tile.width / source.area.width }
      if capture.contains(.height) { height = source.tile.height / source.area.height }
    }
    let updated = desired.isEmpty ? nil : WindowAnchor(width: width, height: height)
    guard updated != old else { return false }
    anchors[window] = updated
    anchorAreas[id]?.outcomes[window] = nil
    return true
  }
}
