import CoreGraphics

/// Frames plus a window's minimized state: what concealing needs.
public protocol ConcealClient: FrameClient {
  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError>
  /// Only for recovering windows minimized by earlier builds.
  func unminimize(_ window: WindowID) -> Result<Void, FrameError>
}

/// What Ballast did to hide one window, and the frame to give back.
public struct Concealment: Equatable, Sendable {
  public enum Method: Equatable, Sendable {
    /// Moved so at most a corner sliver remains on any screen; the verified parked frame.
    case parked(CGRect)
    /// An earlier build recorded this window as minimized by Ballast.
    case minimized
    /// A hide or reveal could not be verified. Keep the restore frame until a verified
    /// reveal or the window closing clears it.
    case unverified
  }

  public let method: Method
  public let restore: CGRect
  /// A shown tile needs visibility, not an exact rollback to its previous origin.
  var strip = false
}

public enum ConcealError: Error, Equatable, Sendable {
  case frame(FrameError)
  /// Every parking spot leaked onto a screen or was clamped.
  case noSafeSpot
  /// The window did not reach an acceptable frame; its last frame.
  case notRestored(CGRect)
  /// The window had no saved restore frame (it was minimized when the switch was prepared)
  /// and is no longer minimized: hiding it now could strand it. Nothing was written.
  case unprepared
  /// The placement was invalidated before a visibility write.
  case cancelled
  /// An earlier session's hide has not been checked against the live window yet.
  case awaitingRecovery
}

public struct SwitchFailure: Equatable, Sendable {
  public enum Step: Equatable, Sendable {
    case conceal
    case reveal
    case focus
  }

  public let window: WindowID
  public let step: Step
  public let error: ConcealError
  /// Windows the rollback could not put back where they were.
  public var stranded: [WindowID] = []
}

/// What one switch did. After a failure, `concealed` and `revealed` are empty: everything was
/// rolled back except `failure.stranded`.
public struct SwitchReport: Equatable, Sendable {
  public var concealed: [WindowID] = []
  public var revealed: [WindowID] = []
  public var failure: SwitchFailure?
  fileprivate(set) var skippedMinimized = 0
  // Activation or the final save can still refuse after the visibility switch.
  fileprivate var repairs: Set<WindowID> = []
  fileprivate var prior: [WindowID: Concealment] = [:]
  // A refused resize restores the actual frame, not an interrupted animation's goal.
  var interrupted: [WindowID: CGRect] = [:]

  public init() {}
}

/// Conceals and reveals individual windows, never whole apps, and remembers only what Ballast
/// changed. Verify every move against all displays; refuse the switch rather than minimize.
public struct Concealer: Sendable {
  /// Points of a parked window left on its corner's screen.
  public static let sliver: CGFloat = 1
  /// Ordinary corner exposure, in square points, before accounting for a clamped title bar.
  public static let maxExposure: CGFloat = 16

  public private(set) var concealed: [WindowID: Concealment] = [:]

  func needsHide(_ window: WindowID) -> Bool {
    guard let record = concealed[window] else { return true }
    return record.method == .unverified
  }

  /// Windows whose hide or reveal could not be verified. A transition that needs them
  /// hidden must hide them again rather than trust the record.
  public var uncertain: Set<WindowID> {
    Set(concealed.compactMap { $0.value.method == .unverified ? $0.key : nil })
  }

  public init() {}

  /// Area of `rect` that shows on any screen.
  public static func exposure(_ rect: CGRect, on screens: [ScreenArea]) -> CGFloat {
    screens.reduce(0) { total, screen in
      let i = screen.frame.intersection(rect)
      return i.isNull ? total : total + i.width * i.height
    }
  }

  /// True when at least half the window shows on some screen.
  public static func isReachable(_ rect: CGRect, on screens: [ScreenArea]) -> Bool {
    rect.width > 0 && rect.height > 0
      && exposure(rect, on: screens) * 2 >= rect.width * rect.height
  }

  /// `frame` when reachable, else the same size (shrunk to fit) at the nearest screen's
  /// visible origin.
  public static func reachable(_ frame: CGRect, on screens: [ScreenArea]) -> CGRect {
    guard !isReachable(frame, on: screens), let i = ScreenArea.index(of: frame, in: screens)
    else { return frame }
    let visible = screens[i].visible
    return CGRect(
      origin: visible.origin,
      size: CGSize(
        width: min(frame.width, visible.width), height: min(frame.height, visible.height)))
  }

  /// Keep the title bar at the bottom of the usable area. Move horizontally clear of the
  /// display first, then try a one-point overlap for apps that require one.
  public static func parkingSpots(for frame: CGRect, on screens: [ScreenArea]) -> [CGRect] {
    let home = ScreenArea.index(of: frame, in: screens)
    let ordered = screens.indices.sorted { a, b in (a == home ? 0 : 1) < (b == home ? 0 : 1) }
    let w = frame.width
    return ordered.flatMap { i -> [CGRect] in
      let screen = screens[i]
      let y = screen.visible.maxY - sliver
      let left = screen.frame.minX - w
      let right = screen.frame.maxX
      return [right, left, right - sliver, left + sliver].map {
        CGRect(origin: CGPoint(x: $0, y: y), size: frame.size)
      }
    }.filter { isParked($0, on: screens) }
  }

  /// AppKit may keep the title bar above the Dock. Allow only a one-point-wide edge
  /// at the bottom in that case, never a strip running down a neighbouring display.
  static func isParked(_ frame: CGRect, on screens: [ScreenArea]) -> Bool {
    guard !screens.isEmpty else { return false }
    if exposure(frame, on: screens) <= maxExposure { return true }
    return screens.allSatisfy { screen in
      let overlap = screen.frame.intersection(frame)
      return overlap.isEmpty
        || (overlap.width <= sliver && overlap.minY >= screen.visible.maxY - 64)
    }
  }

  /// An app can move its own window out of hiding. Leave the write to placement.
  package mutating func noteParkedMove(
    _ window: WindowID, frame: CGRect, screens: [ScreenArea]
  ) -> Bool {
    guard let record = concealed[window], case .parked = record.method,
      !screens.isEmpty, !Self.isParked(frame, on: screens)
    else { return false }
    concealed[window] = Concealment(method: .unverified, restore: record.restore)
    return true
  }

  /// Hides one window. Returns false when it was left alone because it is already minimized
  /// (the user's choice, so Ballast records nothing). On failure the window is put back at its
  /// frame; when that cannot be verified it stays recorded as `unverified`.
  public mutating func conceal(
    _ window: WindowID, screens: [ScreenArea], client: some ConcealClient
  ) -> Result<Bool, ConcealError> {
    conceal(window, restore: nil, prepared: true, screens: screens, client: client)
  }

  /// `intended` is the frame to give back when there is no record yet, else the live frame.
  /// Without `prepared` a window with no record is only skipped (minimized) or refused.
  /// A failed repair must not put a previously hidden window back on screen.
  mutating func conceal(
    _ window: WindowID, restore intended: CGRect?, prepared: Bool = true, wasHidden: Bool = false,
    previous: Concealment.Method? = nil,
    screens: [ScreenArea], client: some ConcealClient, isCurrent: () -> Bool = { true }
  ) -> Result<Bool, ConcealError> {
    let record = concealed[window]
    guard !screens.isEmpty else {
      if let record, case .parked = record.method {
        concealed[window] = Concealment(method: .unverified, restore: record.restore)
      }
      return .failure(.noSafeSpot)
    }
    if let record, record.method != .unverified { return .success(true) }
    let original: CGRect
    switch client.isMinimized(window).flatMap({ minimized in
      minimized ? .success(nil) : client.frame(of: window).map(Optional.some)
    }) {
    case .failure(let error): return .failure(.frame(error))
    case .success(nil): return .success(false)
    case .success(let frame?): original = frame
    }
    guard prepared || record != nil else { return .failure(.unprepared) }
    // An uncertain window keeps the frame it had before Ballast first moved it.
    let restore = record?.restore ?? intended ?? original
    // Already off every screen: verified where it is, nothing to move.
    if record != nil, Self.isParked(original, on: screens) {
      concealed[window] = Concealment(method: .parked(original), restore: restore)
      return .success(true)
    }
    var current = original
    var spots = Self.parkingSpots(for: original, on: screens)
    // A failed selection may already have resized the incoming member to its tile.
    if case .parked(let parked) = previous, parked != spots.first,
      Self.isParked(parked, on: screens)
    {
      spots.insert(parked, at: 0)
    }
    for spot in spots {
      guard isCurrent() else {
        if !wasHidden && current != original {
          putBack(window, restore, from: .success(current), client: client)
        }
        return .failure(.cancelled)
      }
      switch client.setFrame(spot, current: current, of: window).flatMap({
        client.frame(of: window)
      }) {
      case .failure(let error):
        if !wasHidden { putBack(window, restore, from: client.frame(of: window), client: client) }
        return .failure(.frame(error))
      case .success(let readback):
        if Self.isParked(readback, on: screens) {
          concealed[window] = Concealment(method: .parked(readback), restore: restore)
          return .success(true)
        }
        current = readback  // clamped: try the next spot
      }
    }
    if !wasHidden { putBack(window, restore, from: .success(current), client: client) }
    return .failure(.noSafeSpot)
  }

  /// Shows a window Ballast concealed; any other window is left untouched. The record is kept
  /// unless the window verifiably came back onto a screen.
  public mutating func reveal(
    _ window: WindowID, screens: [ScreenArea], client: some ConcealClient
  ) -> Result<Void, ConcealError> {
    reveal(window, at: nil, screens: screens, client: client)
  }

  /// A scrolling column can reveal directly at its new tile, without an intermediate resize,
  /// even when the tile is a strip hanging mostly off the display.
  mutating func reveal(
    _ window: WindowID, at start: CGRect?, exact: Bool = false, screens: [ScreenArea],
    client: some ConcealClient, isCurrent: () -> Bool = { true }
  ) -> Result<Void, ConcealError> {
    guard let record = concealed[window] else { return .success(()) }
    guard !screens.isEmpty else { return .failure(.noSafeSpot) }
    let strip = start == nil && record.strip
    var current: CGRect
    switch record.method {
    case .parked(let parked):
      current = parked
    case .minimized:
      guard isCurrent() else { return .failure(.cancelled) }
      let shown = client.unminimize(window).flatMap { client.isMinimized(window) }
        .flatMap { minimized in minimized ? .failure(.rejected) : client.frame(of: window) }
      switch shown {
      case .failure(let error): return .failure(.frame(error))
      case .success(let frame): current = frame
      }
    case .unverified:
      switch client.frame(of: window) {
      case .failure(let error): return .failure(.frame(error))
      case .success(let frame): current = frame
      }
    }
    // A strip owes visibility, not a particular origin. Respect a move since the last pass.
    var target = start ?? Self.reachable(strip ? current : record.restore, on: screens)
    if strip { target.size = current.size }
    if !FrameApplier.same(current, target) {
      guard client.isAvailable(window.pid) else { return .failure(.frame(.unresponsive)) }
      guard isCurrent() else {
        // A legacy unminimize already changed visibility. Allow rollback to repark it.
        if record.method == .minimized {
          concealed[window] = Concealment(method: .unverified, restore: record.restore)
        }
        return .failure(.cancelled)
      }
      let write = client.setFrame(target, current: current, of: window)
      switch write.flatMap({ client.frame(of: window) }) {
      case .failure(let error):
        if strip { return .failure(.frame(error)) }
        // A timeout can follow a partial move. Only a fresh read can prove a refused
        // reveal left the window parked.
        if case .failure(.rejected) = write, case .success(let frame) = client.frame(of: window),
          Self.isParked(frame, on: screens)
        {
          concealed[window] = Concealment(method: .parked(frame), restore: record.restore)
        } else {
          concealed[window] = Concealment(method: .unverified, restore: record.restore)
        }
        return .failure(.frame(error))
      case .success(let readback): current = readback
      }
    }
    // An uncertain restore may clamp on its destination display. Repairs still need the tile.
    let destination = record.method == .unverified && !strip ? target : start
    guard Self.restored(current, at: destination, on: screens),
      !exact || FrameApplier.same(current, target)
    else {
      if strip { return .failure(.notRestored(current)) }
      let method: Concealment.Method =
        Self.isParked(current, on: screens) ? .parked(current) : .unverified
      concealed[window] = Concealment(method: method, restore: record.restore)
      return .failure(.notRestored(current))
    }
    concealed[window] = nil
    return .success(())
  }

  /// Only the requested Scrolling strip may land mostly offscreen. A clamped frame
  /// must still be reachable, not just nearer the intended display than any other.
  private static func restored(_ frame: CGRect, at target: CGRect?, on screens: [ScreenArea])
    -> Bool
  {
    guard let target else { return isReachable(frame, on: screens) }
    if FrameApplier.same(frame, target) { return !isParked(frame, on: screens) }
    return isReachable(frame, on: screens)
      && ScreenArea.index(of: frame, in: screens) == ScreenArea.index(of: target, in: screens)
  }

  /// Conceals `outgoing`, then reveals `incoming`. Any failure rolls the whole switch back.
  /// A move interrupted by a switch keeps its intended restore frame. `targets` are
  /// actual destination tiles, never intermediate animation frames. `unprepared` windows have
  /// no saved restore frame: one that is no longer minimized fails the switch unmoved.
  /// An exact placement must reach its tile, not just the right display.
  /// `repairs` restore visibility required by the old Space mapping and overflow, too.
  public mutating func switchSpaces(
    conceal outgoing: [WindowID], reveal incoming: [WindowID], screens: [ScreenArea],
    client: some ConcealClient, restoreFrames: [WindowID: CGRect] = [:],
    targets: [WindowID: CGRect] = [:], relocating: [WindowFrame] = [],
    exact: (WindowID) -> Bool = { _ in false },
    unprepared: Set<WindowID> = [], repairs: Set<WindowID> = [], isCurrent: () -> Bool = { true }
  ) -> SwitchReport {
    var report = SwitchReport()
    report.repairs = repairs
    for window in outgoing {
      switch conceal(
        window, restore: restoreFrames[window], prepared: !unprepared.contains(window),
        wasHidden: repairs.contains(window), screens: screens, client: client, isCurrent: isCurrent)
      {
      case .success(true): report.concealed.append(window)
      case .success(false): report.skippedMinimized += 1
      case .failure(let error):
        rollback(
          &report, SwitchFailure(window: window, step: .conceal, error: error), screens, client)
        return report
      }
    }
    for window in incoming {
      guard let record = concealed[window] else { continue }
      let target = targets[window]
      let repairing = repairs.contains(window) && (target == nil || target == record.restore)
      if !repairing { report.prior[window] = record }
      if case .failure(let error) = reveal(
        window, at: target, exact: repairing || exact(window), screens: screens,
        client: client, isCurrent: isCurrent
      ) {
        var failure = SwitchFailure(window: window, step: .reveal, error: error)
        // A targeted reveal or legacy unminimize may already have exposed the window.
        if target != nil || record.method == .minimized, !repairs.contains(window),
          case .failure = repark(window, previous: record.method, screens: screens, client: client)
        {
          failure.stranded.append(window)
        }
        rollback(&report, failure, screens, client)
        return report
      }
      report.revealed.append(window)
    }
    // Already-visible windows change displays without being parked or losing focus.
    for (index, old) in relocating.enumerated() {
      guard let target = targets[old.window] else { continue }
      guard isCurrent() else {
        let failure = SwitchFailure(window: old.window, step: .reveal, error: .cancelled)
        rollback(&report, failure, screens, client, relocating: relocating[..<index])
        return report
      }
      let result = move(
        old.window, from: old.frame, to: target, exact: exact(old.window),
        screens: screens, client: client)
      if case .failure(let error) = result {
        let failure = SwitchFailure(window: old.window, step: .reveal, error: error)
        rollback(&report, failure, screens, client, relocating: relocating[...index])
        return report
      }
    }
    return report
  }

  /// Ordinary display moves allow size clamping; tile selection and undo do not.
  private func move(
    _ id: WindowID, from frame: CGRect, to target: CGRect, exact: Bool,
    screens: [ScreenArea], client: some ConcealClient
  ) -> Result<Void, ConcealError> {
    if FrameApplier.same(frame, target) { return .success(()) }
    return client.setFrame(target, current: frame, of: id).flatMap { client.frame(of: id) }
      .mapError(ConcealError.frame)
      .flatMap { actual in
        Self.restored(actual, at: target, on: screens)
          && (!exact || FrameApplier.same(actual, target))
          ? .success(()) : .failure(.notRestored(actual))
      }
  }

  /// Verify or repeat a hide after a display change or user restore. A failed re-hide
  /// keeps the original restore frame, never the newly exposed one.
  public mutating func repark(
    _ window: WindowID, previous: Concealment.Method? = nil, screens: [ScreenArea],
    client: some ConcealClient
  ) -> Result<Void, ConcealError> {
    guard let record = concealed[window], record.method != .minimized else { return .success(()) }
    concealed[window] = Concealment(method: .unverified, restore: record.restore)
    // A still-parked window needs no move, even when its minimize state is unreadable.
    switch client.frame(of: window) {
    case .failure(let error): return .failure(.frame(error))
    case .success(let frame) where Self.isParked(frame, on: screens):
      concealed[window] = Concealment(method: .parked(frame), restore: record.restore)
      return .success(())
    case .success: break
    }
    return conceal(
      window, restore: nil, prepared: true, wasHidden: true, previous: previous, screens: screens,
      client: client
    ).map { _ in () }
  }

  /// Drops the record of a closed window.
  public mutating func forget(_ window: WindowID) { concealed[window] = nil }

  /// Records a hide made earlier, for `adopt`.
  mutating func insert(_ window: WindowID, _ concealment: Concealment) {
    concealed[window] = concealment
  }

  @discardableResult
  mutating func rollback(
    _ report: inout SwitchReport, _ failure: SwitchFailure, _ screens: [ScreenArea],
    _ client: some ConcealClient, relocating: ArraySlice<WindowFrame> = []
  ) -> SwitchFailure {
    var failure = failure
    if failure.step == .conceal || report.repairs.contains(failure.window),
      concealed[failure.window]?.method == .unverified
    {
      failure.stranded.append(failure.window)
    }
    failure.stranded += undo(report, screens, client, relocating: relocating)
    report = SwitchReport()
    report.failure = failure
    return failure
  }

  /// Also used when the desktop accepted every move but the final recovery write failed.
  mutating func undo(
    _ report: SwitchReport, _ screens: [ScreenArea], _ client: some ConcealClient,
    relocating: ArraySlice<WindowFrame>, interrupted: [WindowID: CGRect] = [:]
  ) -> [WindowID] {
    var stranded: [WindowID] = []
    for old in relocating.reversed() {
      let id = old.window
      guard case .success(let now) = client.frame(of: id),
        case .success = move(
          id, from: now, to: old.frame, exact: true, screens: screens, client: client)
      else {
        concealed[id] = Concealment(method: .unverified, restore: old.frame)
        stranded.append(id)
        continue
      }
    }
    for window in report.revealed.reversed() {
      guard let prior = report.prior[window] else { continue }
      concealed[window] = Concealment(method: .unverified, restore: prior.restore)
      if report.repairs.contains(window) {
        // A new tile may have moved a previously shown window to another display.
        if case .failure = restoreShown(window, screens, client) {
          stranded.append(window)
        }
        continue
      }
      if case .failure = conceal(
        window, restore: nil, wasHidden: true, previous: prior.method, screens: screens,
        client: client)
      {
        stranded.append(window)
      }
    }
    for window in report.concealed.reversed() where !report.repairs.contains(window) {
      if case .failure = restoreShown(window, screens, client, at: interrupted[window]) {
        stranded.append(window)
      }
    }
    return stranded
  }

  private mutating func restoreShown(
    _ window: WindowID, _ screens: [ScreenArea], _ client: some ConcealClient,
    at start: CGRect? = nil
  ) -> Result<Void, ConcealError> {
    // A Scrolling strip was deliberately less than half visible before the switch.
    let frame = start ?? concealed[window]?.restore
    let target = frame.flatMap { Self.isParked($0, on: screens) ? nil : $0 }
    return reveal(window, at: target, exact: true, screens: screens, client: client)
  }

  /// A clamped parking attempt can leave a reachable window far from its original frame.
  private mutating func putBack(
    _ window: WindowID, _ restore: CGRect, from current: Result<CGRect, FrameError>,
    client: some ConcealClient
  ) {
    var now = current
    if case .success(let moved) = now, !FrameApplier.same(moved, restore) {
      let write = client.setFrame(restore, current: moved, of: window)
      now = write.flatMap { client.frame(of: window) }
    }
    if case .success(let back) = now, FrameApplier.same(back, restore) {
      concealed[window] = nil
    } else {
      concealed[window] = Concealment(method: .unverified, restore: restore)
    }
  }
}
