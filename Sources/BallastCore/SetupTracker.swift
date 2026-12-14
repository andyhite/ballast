/// Where every Space goes under one recognized display setup.
public struct ScreenArrangement: Equatable, Sendable {
  public let placement: DisplayPlacement
  public let resolution: SpaceResolution

  /// The display handle that shows `space`, or nil when the Space is not mapped.
  public func display(of space: SpaceID) -> UInt32? {
    resolution.spaces[space].flatMap { placement.displays[$0.role] }
  }
}

/// Follows display snapshots and re-resolves Spaces when the setup changes. It reads the Space
/// model and saved mappings and never changes either. A window's display always derives from
/// its current Space, so no earlier placement is replayed.
public struct SetupTracker: Equatable, Sendable {
  public private(set) var current: ScreenArrangement?

  public init() {}

  /// Returns true when the arrangement changed. A snapshot with no active display (a lid
  /// closing before the external reports) keeps the current arrangement, and a repeat of the
  /// same snapshot changes nothing.
  @discardableResult
  public mutating func displaysChanged(
    _ displays: [DisplayDescriptor], model: SpaceModel, saved: [DisplaySetup: SetupMapping]
  ) -> Bool {
    guard case .recognized(let placement) = SetupRecognizer.recognize(displays) else {
      return false
    }
    let resolution = SpaceMapper.resolve(
      setup: placement.setup, spaceOrder: model.spaceOrder, focused: model.focusedSpace,
      saved: saved[placement.setup], priorVisible: current?.resolution.visible ?? [:])
    let next = ScreenArrangement(placement: placement, resolution: resolution)
    guard next != current else { return false }
    current = next
    return true
  }
}
