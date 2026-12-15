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
  }

  public let method: Method
  public let restore: CGRect
}

public enum ConcealError: Error, Equatable, Sendable {
  case frame(FrameError)
  /// Every parking spot leaked onto a screen or was clamped.
  case noSafeSpot
  /// The window did not come back onto a screen; its last frame.
  case notRestored(CGRect)
}

public struct SwitchFailure: Equatable, Sendable {
  public enum Step: Equatable, Sendable {
    case conceal
    case reveal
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
    if exposure(frame, on: screens) <= maxExposure { return true }
    return screens.allSatisfy { screen in
      let overlap = screen.frame.intersection(frame)
      return overlap.isEmpty
        || (overlap.width <= sliver && overlap.minY >= screen.visible.maxY - 64)
    }
  }

  /// Hides one window. Returns false when it was left alone because it is already minimized
  /// (the user's choice, so Ballast records nothing). On failure the window is back at its frame.
  public mutating func conceal(
    _ window: WindowID, screens: [ScreenArea], client: some ConcealClient
  ) -> Result<Bool, ConcealError> {
    if concealed[window] != nil { return .success(true) }
    let original: CGRect
    switch client.isMinimized(window).flatMap({ minimized in
      minimized ? .success(nil) : client.frame(of: window).map(Optional.some)
    }) {
    case .failure(let error): return .failure(.frame(error))
    case .success(nil): return .success(false)
    case .success(let frame?): original = frame
    }
    var current = original
    for spot in Self.parkingSpots(for: original, on: screens) {
      switch client.setFrame(spot, current: current, of: window).flatMap({
        client.frame(of: window)
      }) {
      case .failure(let error):
        putBack(window, original, client)
        return .failure(.frame(error))
      case .success(let readback):
        if Self.isParked(readback, on: screens) {
          concealed[window] = Concealment(method: .parked(readback), restore: original)
          return .success(true)
        }
        current = readback  // clamped: try the next spot
      }
    }
    if !FrameApplier.same(current, original) { putBack(window, original, client) }
    return .failure(.noSafeSpot)
  }

  /// Shows a window Ballast concealed; any other window is left untouched. The record is kept
  /// unless the window verifiably came back onto a screen.
  public mutating func reveal(
    _ window: WindowID, screens: [ScreenArea], client: some ConcealClient
  ) -> Result<Void, ConcealError> {
    reveal(window, at: nil, screens: screens, client: client)
  }

  /// A scrolling column can reveal directly at its new tile, without an intermediate resize.
  private mutating func reveal(
    _ window: WindowID, at start: CGRect?, screens: [ScreenArea], client: some ConcealClient
  ) -> Result<Void, ConcealError> {
    guard let record = concealed[window] else { return .success(()) }
    let target = Self.reachable(start ?? record.restore, on: screens)
    var current: CGRect
    switch record.method {
    case .parked(let parked):
      current = parked
    case .minimized:
      let shown = client.unminimize(window).flatMap { client.isMinimized(window) }
        .flatMap { minimized in minimized ? .failure(.rejected) : client.frame(of: window) }
      switch shown {
      case .failure(let error): return .failure(.frame(error))
      case .success(let frame): current = frame
      }
    }
    if !FrameApplier.same(current, target) {
      switch client.setFrame(target, current: current, of: window).flatMap({
        client.frame(of: window)
      }) {
      case .failure(let error): return .failure(.frame(error))
      case .success(let readback): current = readback
      }
    }
    guard Self.isReachable(current, on: screens) else { return .failure(.notRestored(current)) }
    concealed[window] = nil
    return .success(())
  }

  /// Conceals `outgoing`, then reveals `incoming`. Any failure rolls the whole switch back.
  /// A move interrupted by a switch keeps its intended restore frame. `targets` are
  /// actual destination tiles, never intermediate animation frames.
  public mutating func switchSpaces(
    conceal outgoing: [WindowID], reveal incoming: [WindowID], screens: [ScreenArea],
    client: some ConcealClient, restoreFrames: [WindowID: CGRect] = [:],
    targets: [WindowID: CGRect] = [:]
  ) -> SwitchReport {
    var report = SwitchReport()
    var prior: [WindowID: Concealment] = [:]
    for window in outgoing {
      let already = concealed[window] != nil
      switch conceal(window, screens: screens, client: client) {
      case .success(true):
        report.concealed.append(window)
        if !already, let original = restoreFrames[window], let c = concealed[window] {
          concealed[window] = Concealment(method: c.method, restore: original)
        }
      case .success(false): continue
      case .failure(let error):
        rollback(
          &report, SwitchFailure(window: window, step: .conceal, error: error), screens, client,
          prior: prior)
        return report
      }
    }
    for window in incoming where concealed[window] != nil {
      if targets[window] != nil { prior[window] = concealed[window] }
      if case .failure(let error) = reveal(
        window, at: targets[window], screens: screens, client: client)
      {
        rollback(
          &report, SwitchFailure(window: window, step: .reveal, error: error), screens, client,
          prior: prior)
        return report
      }
      report.revealed.append(window)
    }
    return report
  }

  /// Hides again a parked window that a display change left showing, keeping the frame it
  /// comes back to. One still hidden on the new screens only has its parked frame updated.
  /// Minimized windows need nothing. On failure the record is kept as it was.
  public mutating func repark(
    _ window: WindowID, screens: [ScreenArea], client: some ConcealClient
  ) -> Result<Void, ConcealError> {
    guard let record = concealed[window], case .parked = record.method else { return .success(()) }
    let frame: CGRect
    switch client.frame(of: window) {
    case .failure(let error): return .failure(.frame(error))
    case .success(let now): frame = now
    }
    if Self.isParked(frame, on: screens) {
      concealed[window] = Concealment(method: .parked(frame), restore: record.restore)
      return .success(())
    }
    concealed[window] = nil
    let result = conceal(window, screens: screens, client: client)
    guard case .success(true) = result, let method = concealed[window]?.method else {
      concealed[window] = record
      return result.map { _ in () }
    }
    concealed[window] = Concealment(method: method, restore: record.restore)
    return .success(())
  }

  /// Drops the record of a closed window.
  public mutating func forget(_ window: WindowID) { concealed[window] = nil }

  /// Records a hide made earlier, for `adopt`.
  mutating func insert(_ window: WindowID, _ concealment: Concealment) {
    concealed[window] = concealment
  }

  private mutating func rollback(
    _ report: inout SwitchReport, _ failure: SwitchFailure, _ screens: [ScreenArea],
    _ client: some ConcealClient, prior: [WindowID: Concealment]
  ) {
    var failure = failure
    for window in report.revealed.reversed() {
      if case .failure = conceal(window, screens: screens, client: client) {
        failure.stranded.append(window)
      } else if let old = prior[window], let c = concealed[window] {
        concealed[window] = Concealment(method: c.method, restore: old.restore)
      }
    }
    for window in report.concealed.reversed() {
      if case .failure = reveal(window, screens: screens, client: client) {
        failure.stranded.append(window)
      }
    }
    report = SwitchReport()
    report.failure = failure
  }

  private func putBack(_ window: WindowID, _ frame: CGRect, _ client: some ConcealClient) {
    if case .success(let now) = client.frame(of: window), !FrameApplier.same(now, frame) {
      _ = client.setFrame(frame, current: now, of: window)
    }
  }
}
