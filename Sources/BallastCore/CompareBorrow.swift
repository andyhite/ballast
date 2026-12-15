import CoreGraphics

public protocol CompareDesktop: SpaceDesktop {
  func setReservedSource(_ source: WindowFrame?)
}

extension FrameClient {
  /// A clamp is not a successful split or a verified return, even on the right display.
  func moveExactly(_ id: WindowID, from frame: CGRect, to target: CGRect)
    -> Result<CGRect, ConcealError>
  {
    if frame == target { return .success(frame) }
    return setFrame(target, current: frame, of: id).flatMap { self.frame(of: id) }
      .mapError(ConcealError.frame)
      .flatMap { FrameApplier.same($0, target) ? .success($0) : .failure(.notRestored($0)) }
  }
}

extension SpaceSession {
  public func isComparing(_ window: WindowID) -> Bool {
    borrowed.contains { $0.window.id == window }
  }

  public func reservesLayout(_ space: SpaceID) -> Bool {
    borrowed.contains { model.spaceID(containing: $0.window.id) == space }
  }

  public var pendingComparisonReturns: [WindowID] {
    guard case .returning = comparison.phase else { return [] }
    return borrowed.map(\.window.id)
  }

  private func comparisonInput(
    _ windows: [WindowID], desktop: some CompareDesktop, config: Configuration,
    minimums: [WindowID: CGSize]
  ) throws(CompareRefusal) -> LayoutInput {
    guard let display = setup.current?.display(of: model.focusedSpace),
      let screen = desktop.screens.first(where: { $0.id == display })
    else { throw .wrongPhase }
    var frames: [WindowID: CGRect] = [:]
    for id in windows {
      guard desktop.isConcealable(id), isRevealable(id, desktop: desktop),
        let key = desktop.key(id),
        !desktop.carried.leftover.hidden.contains(where: { $0.window == key }),
        case .success(let frame) = desktop.client.frame(of: id)
      else { throw .unavailable(id) }
      frames[id] = frame
    }
    return LayoutInput(
      screen: screen, screens: desktop.screens, config: config, windows: windows, floating: [],
      minimums: minimums, frames: frames)
  }

  @discardableResult
  public mutating func startComparison(
    focused: WindowID, desktop: some CompareDesktop, config: Configuration = .defaults,
    minimums: [WindowID: CGSize] = [:], fixed: Set<WindowID> = []
  ) throws(CompareRefusal) -> CompareSplit {
    guard case .idle = comparison.phase else { throw .wrongPhase }
    let input = try comparisonInput([focused], desktop: desktop, config: config, minimums: minimums)
    var next = comparison
    try next.start(focused: focused, in: self, input: input, fixed: fixed)
    guard case .picking(let home, let split) = next.phase else { throw .wrongPhase }
    try borrow(home, into: next, desktop: desktop)
    try placePane(focused, at: split.left, desktop: desktop)
    return split
  }

  @discardableResult
  public mutating func selectComparison(
    _ window: WindowID, desktop: some CompareDesktop, config: Configuration = .defaults,
    minimums: [WindowID: CGSize] = [:], fixed: Set<WindowID> = []
  ) throws(CompareRefusal) -> CompareSplit {
    guard case .picking(let original, _) = comparison.phase else { throw .wrongPhase }
    guard window != original.window else { throw .duplicate }
    let input = try comparisonInput(
      [original.window, window], desktop: desktop, config: config, minimums: minimums)
    let next = try comparison.selecting(window, in: self, input: input, fixed: fixed)
    guard case .active(_, let partner, let split) = next.phase else { throw .wrongPhase }
    try borrow(partner, into: next, desktop: desktop)
    try placePane(original.window, at: split.left, desktop: desktop)
    try placePane(window, at: split.right, desktop: desktop)
    desktop.activate(window)
    return split
  }

  private mutating func borrow(
    _ home: CompareSession.Home, into next: CompareSession, desktop: some CompareDesktop
  ) throws(CompareRefusal) {
    let id = home.window
    guard let key = desktop.key(id) else { throw .unavailable(id) }
    var parked: CGRect?
    let method = concealer.concealed[id]?.method
    if case .parked(let frame) = method { parked = frame }
    var record = RecoveryRecord(
      window: key, restore: home.frame, parked: parked, minimized: method == .minimized)
    record.compareVisible = home.visible
    borrowed.append(record)
    guard save(to: desktop) else {
      borrowed.removeLast()
      throw .unavailable(id)
    }
    guard desktop.willMove(hiding: [], showing: [id], from: [], to: []) else {
      borrowed.removeLast()
      save(to: desktop)
      throw .unavailable(id)
    }
    comparison = next
    if let source = next.reservedSource { desktop.setReservedSource(source) }
  }

  @discardableResult
  public mutating func resizeComparison(by delta: CGFloat, desktop: some CompareDesktop)
    throws(CompareRefusal) -> CompareSplit
  {
    comparison.resize(by: delta)
    guard case .active(let left, let right, let split) = comparison.phase else {
      throw .wrongPhase
    }
    try placePane(left.window, at: split.left, desktop: desktop)
    try placePane(right.window, at: split.right, desktop: desktop)
    return split
  }

  private mutating func placePane(_ id: WindowID, at target: CGRect, desktop: some CompareDesktop)
    throws(CompareRefusal)
  {
    let client = desktop.client
    if concealer.concealed[id] != nil {
      let revealed = concealer.reveal(id, at: target, screens: desktop.screens, client: client)
      // Once shown, a later minimize belongs to the user, even if the split write failed.
      if let index = borrowed.firstIndex(where: { $0.window.id == id && $0.minimized }),
        concealer.concealed[id] == nil || client.isMinimized(id) == .success(false)
      {
        borrowed[index].minimized = false
        guard save(to: desktop) else {
          endComparison(.interrupted, desktop: desktop)
          throw .unavailable(id)
        }
      }
      if case .success = revealed, case .success(let frame) = client.frame(of: id),
        FrameApplier.same(frame, target)
      {
        return
      }
    } else if case .success(let frame) = client.frame(of: id),
      case .success = client.moveExactly(id, from: frame, to: target)
    {
      return
    }
    endComparison(.interrupted, desktop: desktop)
    throw .unavailable(id)
  }

  /// Release the plate immediately. Each side independently leaves the recovery file only
  /// after a verified return or confirmed close. Retries never replay an activation.
  @discardableResult
  public mutating func endComparison(_ exit: CompareSession.Exit, desktop: some CompareDesktop)
    -> Bool
  {
    let reserved = comparison.reservedSource
    let plan = comparison.end(exit, in: model)
    guard case .returning = comparison.phase else { return comparison.phase == .idle }
    if reserved != nil { desktop.setReservedSource(nil) }
    for index in borrowed.indices.reversed() {
      let record = borrowed[index]
      let id = record.window.id
      if model.spaceID(containing: id) != nil {
        guard desktop.key(id) == record.window, !desktop.isAppHidden(id.pid) else { continue }
        // A failed reveal may have written a partial frame despite leaving the old hide.
        concealer.forget(id)
        guard
          case .success = concealer.adopt(
            record, screens: desktop.screens, client: desktop.client)
        else { continue }
      }
      borrowed.remove(at: index)
    }
    if borrowed.isEmpty { comparison.returned() }
    save(to: desktop)
    if let id = plan?.activate, !isComparing(id) { desktop.activate(id) }
    return borrowed.isEmpty
  }
}
