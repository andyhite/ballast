import CoreGraphics
import Foundation

public protocol CompareDesktop: SpaceDesktop {
  func setReservedSource(_ source: WindowFrame?)
  func learnComparisonMinimum(_ window: WindowID, size: CGSize)
  /// Live foreground standard window, never a notification's possibly stale sender.
  var comparisonFocus: WindowID? { get }
  func isCurrent() -> Bool
  /// Recheck after raising the window, before making its application frontmost.
  func activate(_ window: WindowID, confirming current: @escaping () -> Bool) -> Bool
}

extension FrameClient {
  fileprivate func moveAndRead(_ id: WindowID, from frame: CGRect, to target: CGRect)
    -> Result<CGRect, ConcealError>
  {
    if frame == target { return .success(frame) }
    return setFrame(target, current: frame, of: id).flatMap { self.frame(of: id) }
      .mapError(ConcealError.frame)
  }

  func moveExactly(_ id: WindowID, from frame: CGRect, to target: CGRect)
    -> Result<CGRect, ConcealError>
  {
    moveAndRead(id, from: frame, to: target)
      .flatMap { FrameApplier.same($0, target) ? .success($0) : .failure(.notRestored($0)) }
  }
}

/// Worker-local preview only. A title or focus change doesn't affect whether a pair fits.
package struct ComparePickerCache {
  private var picker: UUID?
  private var windows: [WindowSummary] = []
  private var originalFrame: CGRect?
  private var minimums: [WindowID: CGSize] = [:]
  private var visible: Set<WindowID> = []
  private var refused: [WindowID: CompareRefusal] = [:]

  package init() {}

  /// A minimize or app hide need not change the AX listing or the last layout.
  package mutating func invalidate() { picker = nil }

  /// WindowServer can catch a missed AX notification. Ignore unrelated windows.
  package mutating func observeVisibility(_ onScreen: Set<WindowID>) {
    for row in windows {
      let target = row.name?.target ?? row.id
      if visible.contains(target) != onScreen.contains(target) {
        invalidate()
        break
      }
    }
    visible = onScreen
  }

  private static func sameCandidate(_ old: WindowSummary, _ new: WindowSummary) -> Bool {
    old.id == new.id && old.name == new.name && old.space == new.space
      && old.listed == new.listed && old.concealed == new.concealed
      && old.overflowed == new.overflowed && old.inLayout == new.inLayout
  }

  package mutating func refusals(
    for rows: [WindowSummary], in session: SpaceSession, originalFrame: CGRect?,
    desktop: some CompareDesktop, config: Configuration, minimums: [WindowID: CGSize],
    isFixed: (WindowID) -> Bool
  ) -> [WindowID: CompareRefusal] {
    guard session.comparison.handlesEscape else {
      self = Self()
      return [:]
    }
    if picker == session.comparison.id, self.originalFrame == originalFrame,
      self.minimums == minimums, windows.elementsEqual(rows, by: Self.sameCandidate)
    {
      return refused
    }
    picker = session.comparison.id
    windows = rows
    self.originalFrame = originalFrame
    self.minimums = minimums
    refused = session.comparisonRefusals(
      for: rows, desktop: desktop, config: config, minimums: minimums, isFixed: isFixed)
    return refused
  }
}

extension SpaceSession {
  public func isComparing(_ window: WindowID) -> Bool {
    borrowed.contains { $0.tile == window }
  }

  public func reservesLayout(_ space: SpaceID) -> Bool {
    comparison.id != nil && borrowed.contains { model.spaceID(containing: $0.tile) == space }
  }

  public var pendingComparisonReturns: [WindowID] {
    guard case .returning = comparison.phase else { return [] }
    return borrowed.map(\.tile)
  }

  private func comparisonFrame(_ id: WindowID, desktop: some CompareDesktop)
    throws(CompareRefusal) -> CGRect
  {
    guard desktop.canRecordHide(id), let key = desktop.key(id),
      !desktop.carried.leftover.hidden.contains(where: { $0.window == key }),
      case .success(let eligible) = desktop.desktopPlacement(id)
    else { throw .unavailable(id) }
    guard eligible else { throw .notOnDesktop(id) }
    guard let minimized = minimizedByUser(id, desktop: desktop) else { throw .unavailable(id) }
    guard !minimized else { throw .notOnDesktop(id) }
    guard case .success(let frame) = desktop.client.frame(of: id) else { throw .unavailable(id) }
    return frame
  }

  private func comparisonInput(
    _ windows: [WindowID], desktop: some CompareDesktop, config: Configuration,
    minimums: [WindowID: CGSize]
  ) throws(CompareRefusal) -> LayoutInput {
    guard let display = setup.current?.display(of: model.focusedSpace),
      let screen = desktop.screens.first(where: { $0.id == display })
    else { throw .wrongPhase }
    var frames: [WindowID: CGRect] = [:]
    for id in windows { frames[id] = try comparisonFrame(id, desktop: desktop) }
    return LayoutInput(
      screen: screen, screens: desktop.screens, config: config, windows: windows, floating: [],
      minimums: minimums, frames: frames)
  }

  /// Probe the original once for the whole picker. Acceptance reads both windows again.
  package func comparisonRefusals(
    for windows: [WindowSummary], desktop: some CompareDesktop, config: Configuration,
    minimums: [WindowID: CGSize], isFixed: (WindowID) -> Bool
  ) -> [WindowID: CompareRefusal] {
    guard case .picking(let left, _) = comparison.phase else { return [:] }
    let original = left.window
    var input: LayoutInput
    do {
      input = try comparisonInput([original], desktop: desktop, config: config, minimums: minimums)
    } catch {
      return Dictionary(
        windows.lazy.map { ($0.id, error) }, uniquingKeysWith: { first, _ in first })
    }
    var refused: [WindowID: CompareRefusal] = [:]
    for window in windows where window.id != original {
      let id = window.id
      do {
        input.frames[id] = try comparisonFrame(id, desktop: desktop)
        _ = try comparison.selecting(id, in: self, input: input, fixed: isFixed(id) ? [id] : [])
      } catch {
        refused[id] = error
      }
    }
    return refused
  }

  @discardableResult
  public mutating func startComparison(
    focused: WindowID, desktop: some CompareDesktop, config: Configuration = .defaults,
    minimums: [WindowID: CGSize] = [:], fixed: Set<WindowID> = [],
    pickerMinimum: CGSize = LayoutGeometry.minimumTile
  ) throws(CompareRefusal) -> CompareSplit {
    if case .returning = comparison.phase, let pane = borrowed.first {
      throw .returning(pane.tile)
    }
    guard case .idle = comparison.phase else { throw .wrongPhase }
    let input = try comparisonInput([focused], desktop: desktop, config: config, minimums: minimums)
    var next = comparison
    try next.start(
      focused: focused, in: self, input: input, fixed: fixed, pickerMinimum: pickerMinimum)
    guard case .picking(let home, let split) = next.phase else { throw .wrongPhase }
    try borrow(home, into: next, desktop: desktop)
    return try placeComparison(split, desktop: desktop)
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
    guard case .active(_, let partner, let proposed) = next.phase else { throw .wrongPhase }
    try borrow(partner, into: next, desktop: desktop)
    let split = try placeComparison(proposed, desktop: desktop)
    if !endComparisonIfFocusMoved(desktop: desktop), let panes = comparison.panes {
      desktop.activate(window, from: panes)
    }
    return split
  }

  private mutating func borrow(
    _ home: CompareSession.Home, into next: CompareSession, desktop: some CompareDesktop
  ) throws(CompareRefusal) {
    let id = home.window
    guard let key = desktop.key(id) else { throw .unavailable(id) }
    var parked: CGRect?
    if case .parked(let frame) = concealer.concealed[id]?.method { parked = frame }
    var record = RecoveryRecord(window: key, restore: home.frame, parked: parked)
    record.compareVisible = home.visible
    borrowed.append(BorrowedPane(tile: id, record: record))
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
    guard case .active(_, _, let split) = comparison.phase else { throw .wrongPhase }
    return try placeComparison(split, desktop: desktop)
  }

  private mutating func placeComparison(_ proposed: CompareSplit, desktop: some CompareDesktop)
    throws(CompareRefusal) -> CompareSplit
  {
    guard let panes = comparison.panes else { throw .wrongPhase }
    do throws(CompareRefusal) {
      var split = proposed
      let left = try placePane(panes.original, at: split.left, desktop: desktop)
      if !split.left.contains(left) {
        split = try comparison.fit(left, in: split.left, for: panes.original)
        guard split.left.contains(left) else { throw .unavailable(panes.original) }
      }
      guard let partner = panes.partner else { return split }
      let right = try placePane(partner, at: split.right, desktop: desktop)
      if !split.right.contains(right) {
        // A wider right pane also moves its origin. Shrink the left before moving it over.
        split = try comparison.fit(right, in: split.right, for: partner)
        let adjusted = try placePane(panes.original, at: split.left, desktop: desktop)
        guard split.left.contains(adjusted) else { throw .tooNarrow }
        let repositioned = try placePane(partner, at: split.right, desktop: desktop)
        guard split.right.contains(repositioned) else { throw .unavailable(partner) }
      }
      return split
    } catch {
      if error != .wrongPhase { endComparison(.interrupted, desktop: desktop) }
      throw error
    }
  }

  private mutating func placePane(_ id: WindowID, at target: CGRect, desktop: some CompareDesktop)
    throws(CompareRefusal) -> CGRect
  {
    guard desktop.isCurrent() else {
      interruptComparison(desktop: desktop)
      throw .wrongPhase
    }
    guard let index = borrowed.firstIndex(where: { $0.tile == id }) else { throw .wrongPhase }
    let client = desktop.client
    let actual: CGRect
    if concealer.concealed[id] != nil {
      let revealed = concealer.reveal(id, at: target, screens: desktop.screens, client: client)
      guard case .success = revealed, case .success(let frame) = client.frame(of: id) else {
        throw .unavailable(id)
      }
      actual = frame
    } else if case .success(let frame) = client.frame(of: id),
      case .success(let moved) = client.moveAndRead(id, from: frame, to: target)
    {
      actual = moved
    } else {
      throw .unavailable(id)
    }
    // Even a one-point position error can cross a zero-gap divider.
    guard actual.origin == target.origin, actual.size.width > 0, actual.size.height > 0,
      actual.width.isFinite, actual.height.isFinite
    else { throw .unavailable(id) }
    // Compare has no rounding tolerance across the divider. Learn only the axes that clamped.
    if actual.width > target.width || actual.height > target.height {
      desktop.learnComparisonMinimum(
        id,
        size: CGSize(
          width: actual.width > target.width ? actual.width : 0,
          height: actual.height > target.height ? actual.height : 0))
    }
    // Clients can round down to character cells. Only the readback identifies a write echo.
    borrowed[index].placed = actual
    return actual
  }

  /// AX notifications can arrive late or not at all. A sweep checks both live panes.
  package mutating func checkComparisonPanes(
    _ window: WindowID? = nil, desktop: some CompareDesktop
  ) {
    guard comparison.id != nil, desktop.isCurrent() else { return }
    let changed = borrowed.contains { pane in
      let id = pane.tile
      guard window == nil || window == id else { return false }
      if desktop.desktopPlacement(id) == .success(false)
        || minimizedByUser(id, desktop: desktop) == true
      {
        return true
      }
      guard let placed = pane.placed, case .success(let live) = desktop.client.frame(of: id)
      else { return false }
      return live != placed
    }
    if changed { endComparison(.interrupted, desktop: desktop) }
  }

  /// Invalidate callbacks and remove the plate now; wait for settled screens before writing.
  public mutating func interruptComparison(desktop: some CompareDesktop) {
    let reserved = comparison.reservedSource
    if comparison.end(.interrupted, in: model) != nil, reserved != nil {
      desktop.setReservedSource(nil)
    }
  }

  @discardableResult
  public mutating func endComparisonIfFocusMoved(desktop: some CompareDesktop) -> Bool {
    guard comparison.id != nil else { return false }
    guard desktop.isCurrent() else {
      interruptComparison(desktop: desktop)
      return true
    }
    guard let id = desktop.comparisonFocus, !isComparing(id) else { return false }
    endComparison(.activated(id), desktop: desktop)
    return true
  }

  /// Release the plate immediately. Each side independently leaves the recovery file only
  /// after a verified return or confirmed close. Retries never replay an activation.
  /// Only background polls wait for backoff; explicit retries and lifecycle exits try now.
  @discardableResult
  public mutating func endComparison(
    _ exit: CompareSession.Exit, desktop: some CompareDesktop, revealingAll: Bool = false,
    pollAt: Double? = nil
  ) -> Bool {
    let panes = comparison.panes
    let reserved = comparison.reservedSource
    let plan = comparison.end(exit, in: model)
    guard case .returning = comparison.phase else { return comparison.phase == .idle }
    if reserved != nil { desktop.setReservedSource(nil) }
    for index in borrowed.indices.reversed() {
      let pane = borrowed[index]
      if let pollAt, pollAt < pane.retryAt { continue }
      let id = pane.tile
      guard desktop.isCurrent(), let host = desktop.key(id),
        var record = pane.record.retargeted(to: host),
        desktop.desktopPlacement(id) == .success(true)
      else { continue }
      var screens = desktop.screens
      if let space = model.spaceID(containing: id) {
        // A retry can follow a Space switch or undock. The old visibility is no longer binding.
        record.compareVisible =
          revealingAll
          || (isShown(space) && !overflowed.contains(id) && !isInactiveMember(id, desktop))
        if record.compareVisible == true, let display = setup.current?.display(of: space),
          let screen = screens.first(where: { $0.id == display })
        {
          screens = [screen]
        }
      } else {
        // Late tab proof can transfer a live borrow to an ignored route with no Space.
        record.compareVisible = true
      }
      // A failed reveal may have written a partial frame despite leaving the old hide.
      concealer.forget(id)
      guard
        case .success = concealer.adopt(
          record, as: id, screens: screens, client: desktop.client)
      else {
        borrowed[index].failures += 1
        borrowed[index].retryAt =
          (pollAt ?? ProcessInfo.processInfo.systemUptime)
          + Recovery.retryDelay(after: borrowed[index].failures)
        continue
      }
      borrowed.remove(at: index)
    }
    if borrowed.isEmpty { comparison.returned() }
    save(to: desktop)
    if let id = plan?.activate, !isComparing(id), let panes {
      desktop.activate(id, from: panes)
    }
    return borrowed.isEmpty
  }
}
