import CoreGraphics

/// One display's rectangles in Accessibility coordinates: origin at the primary display's
/// top-left, y growing down, in points. Displays left of or above the primary have negative
/// origins; mixed backing scales share the same point space.
public struct ScreenArea: Equatable, Sendable {
  public let id: UInt32
  /// The whole display.
  public let frame: CGRect
  /// The display minus the menu bar and Dock.
  public let visible: CGRect
  /// The compact strip both Ballast bars share at the top of `visible`, below any camera
  /// housing. Nil without bars, or when reserving it would leave too small a work area.
  public let bar: CGRect?
  package let motionInterval: Double

  /// A 34-point island with three points of breathing room above and below.
  public static let barHeight: CGFloat = 40

  /// - Parameters:
  ///   - frame, visible: `NSScreen.frame` and `visibleFrame` (Cocoa: y up from the primary's
  ///     bottom-left).
  ///   - primaryHeight: the height of the display whose Cocoa origin is (0, 0).
  ///   - bars: reserve the bar strip.
  ///   - cutoutTop: `NSScreen.safeAreaInsets.top`, the camera housing's depth.
  ///   - maximumFramesPerSecond: the refresh rate reported by `NSScreen`.
  public init(
    id: UInt32, frame: CGRect, visible: CGRect, primaryHeight: CGFloat, bars: Bool = false,
    cutoutTop: CGFloat = 0, maximumFramesPerSecond: Int = 60
  ) {
    self.id = id
    motionInterval = 1 / Double(maximumFramesPerSecond > 0 ? maximumFramesPerSecond : 60)
    self.frame = Self.flip(frame, primaryHeight)
    self.visible = Self.flip(visible, primaryHeight)
    bar = bars ? Self.strip(frame: self.frame, visible: self.visible, cutoutTop: cutoutTop) : nil
  }

  /// What layouts keep clear of: the bar strip, when there is one.
  public var reserved: EdgeInsets {
    bar.map { EdgeInsets(top: $0.maxY - visible.minY) } ?? EdgeInsets()
  }

  /// `reserved`, or with auto-hide only the clearance above the strip (camera housing, hidden
  /// menu bar), which stays unusable either way.
  public func reserved(autoHide: Bool) -> EdgeInsets {
    guard autoHide else { return reserved }
    return bar.map { EdgeInsets(top: $0.minY - visible.minY) } ?? EdgeInsets()
  }

  private static func strip(frame: CGRect, visible: CGRect, cutoutTop: CGFloat) -> CGRect? {
    let top = max(visible.minY, frame.minY + cutoutTop).rounded(.up)
    let strip = CGRect(x: visible.minX, y: top, width: visible.width, height: barHeight)
    let reserved = EdgeInsets(top: strip.maxY - visible.minY)
    return LayoutGeometry.keepsReserved(bounds: visible, reserved: reserved) ? strip : nil
  }

  /// Converts between Cocoa and Accessibility rectangles; its own inverse.
  public static func flip(_ r: CGRect, _ primaryHeight: CGFloat) -> CGRect {
    let r = r.standardized
    return CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
  }

  /// The screen a window belongs to: the one it overlaps most, else the nearest.
  public static func index(of window: CGRect, in screens: [ScreenArea]) -> Int? {
    func overlap(_ s: ScreenArea) -> CGFloat {
      let i = s.frame.intersection(window)
      return i.isNull ? 0 : i.width * i.height
    }
    func distance(_ s: ScreenArea) -> CGFloat {
      let dx = max(s.frame.minX - window.midX, 0, window.midX - s.frame.maxX)
      let dy = max(s.frame.minY - window.midY, 0, window.midY - s.frame.maxY)
      return dx * dx + dy * dy
    }
    guard !screens.isEmpty else { return nil }
    let best = screens.indices.max { overlap(screens[$0]) < overlap(screens[$1]) }!
    if overlap(screens[best]) > 0 { return best }
    return screens.indices.min { distance(screens[$0]) < distance(screens[$1]) }
  }

  /// Whether another of `screens` touches this display's left and right edges, side by side.
  public func neighbours(in screens: [ScreenArea]) -> (left: Bool, right: Bool) {
    let beside = screens.filter {
      $0.id != id && $0.frame.minY < frame.maxY && $0.frame.maxY > frame.minY
    }
    return (
      beside.contains { abs($0.frame.maxX - frame.minX) <= 1 },
      beside.contains { abs($0.frame.minX - frame.maxX) <= 1 }
    )
  }
}

public enum FrameError: Error, Equatable, Sendable {
  /// The app timed out, answered too slowly or is still cooling down.
  case unresponsive
  /// The window refused or no longer exists.
  case rejected
}

/// Reads and writes window frames. Ballast's Accessibility client is the real one.
public protocol FrameClient {
  func frame(of window: WindowID) -> Result<CGRect, FrameError>
  /// Requests `target`; `current` lets the client skip unchanged components.
  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  /// False while `pid`'s owner is left alone after a timeout (`OwnerGate`).
  func isAvailable(_ pid: Int32) -> Bool
}

extension FrameClient {
  public func isAvailable(_ pid: Int32) -> Bool { true }
}

public enum FrameOutcome: Equatable, Sendable {
  case unchanged
  case animating
  /// Written and verified by readback.
  case moved
  /// The app kept a different frame after every attempt; Ballast accepts it until the target
  /// changes.
  case clamped(CGRect)
  case failed(FrameError)
}

/// What one pass did.
public struct FrameReport: Equatable, Sendable {
  public var outcomes: [WindowID: FrameOutcome] = [:]
  var raisedMinimums: Set<WindowID> = []
  package internal(set) var interrupted: Set<WindowID> = []
  package var retrying: Set<WindowID> = []
  var completedResizes: [PendingAnchor] = []
  package var hasCompletedResizes: Bool { !completedResizes.isEmpty }
  /// `setFrame` calls made.
  public var writes = 0

  public init() {}

  public func count(_ match: (FrameOutcome) -> Bool) -> Int { outcomes.values.filter(match).count }

  public var summary: String {
    let clamped = count { if case .clamped = $0 { true } else { false } }
    let failed = count { if case .failed = $0 { true } else { false } }
    return
      "\(count { $0 == .moved }) moved, \(count { $0 == .unchanged }) unchanged, "
      + "\(count { $0 == .animating }) animating, "
      + "\(clamped) clamped, \(failed) failed, \(writes) writes"
  }
}

/// Who changed a window's frame.
public enum FrameChange: Equatable, Sendable {
  case own
  case user
}

/// Applies layout frames to windows with bounded effort. Only changed frames are written,
/// every write is verified by readback, an app that clamps is accepted rather than fought,
/// and an owner the client reports unavailable is not asked at all.
public struct FrameApplier: Sendable {
  /// Frames within this many points of each other are equal.
  public static let tolerance: CGFloat = 1
  /// Writes per window per pass, retries included.
  public static let maxAttempts = 3

  private struct Settled: Sendable {
    let target: CGRect
    let actual: CGRect
  }

  /// Targets the app would not take, with the frame it kept.
  private var settled: [WindowID: Settled] = [:]
  /// The last frame Ballast verified per window; a notification at that frame is its own.
  private var applied: [WindowID: CGRect] = [:]
  /// Possible frames after a failed write or post-reveal read, never verified `applied` frames.
  private(set) var uncertain: [WindowID: (before: CGRect, target: CGRect?)] = [:]
  private var motion: [WindowID: WindowMotion] = [:]
  /// Sizes apps refused to go below, for `LayoutInput.minimums`.
  public private(set) var learnedMinimums: [WindowID: CGSize] = [:]

  public init() {}

  public static func same(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
      && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
  }

  /// Reads current frames. Windows whose owner is unavailable, or that fail, are reported
  /// failed and left out.
  public mutating func read(
    _ windows: [WindowID], client: some FrameClient, report: inout FrameReport
  ) -> [WindowID: CGRect] {
    var frames: [WindowID: CGRect] = [:]
    for window in windows {
      if !client.isAvailable(window.pid) {
        report.outcomes[window] = .failed(.unresponsive)
        continue
      }
      switch client.frame(of: window) {
      case .success(let frame):
        observed(window, at: frame)
        frames[window] = frame
      case .failure(let error): fail(window, error, &report)
      }
    }
    return frames
  }

  /// Writes every target that differs from `current`. Windows missing from `current` are skipped.
  public mutating func apply(
    _ targets: [WindowFrame], current: [WindowID: CGRect], now: Double,
    client: some FrameClient, report: inout FrameReport, animated: Bool = false
  ) {
    for target in targets {
      guard let frame = current[target.window] else { continue }
      apply(target, from: frame, now: now, client: client, report: &report, animated: animated)
    }
  }

  /// Check the initiating window before moving any neighbour into the proposed space.
  package mutating func apply(
    _ pass: LayoutPass, current: [WindowID: CGRect], now: Double,
    client: some FrameClient, report: inout FrameReport, animated: Bool, screens: [ScreenArea] = []
  ) -> FrameOutcome? {
    let interval = screens.first { $0.id == pass.anchorArea.screen }?.motionInterval
    var outcome: FrameOutcome?
    if let resize = pass.resizedAnchor {
      let window = resize.window
      guard let target = pass.placed.first(where: { $0.window == window }),
        let frame = current[window]
      else { return nil }
      apply(
        target, from: frame, now: now, client: client, report: &report, animated: animated,
        interval: interval)
      outcome = report.outcomes[window]
      switch outcome {
      case .animating: motion[window]?.resize = resize
      case .failed, nil: return outcome
      case .moved, .unchanged, .clamped:
        if ignored(resize, from: frame) { return nil }
      }
    }
    for target in pass.placed where target.window != pass.resizedAnchor?.window {
      guard let frame = current[target.window] else {
        // A direct reveal can land at its tile before the refresh times out. The next
        // pass may omit this owner, so keep the tile for recovery, not for motion.
        uncertain[target.window] = (target.frame, nil)
        continue
      }
      apply(
        target, from: frame, now: now, client: client, report: &report, animated: animated,
        interval: interval, reusing: pass.reusedResizes[target.window])
    }
    return outcome
  }

  private mutating func apply(
    _ target: WindowFrame, from frame: CGRect, now: Double, client: some FrameClient,
    report: inout FrameReport, animated: Bool, interval: Double? = nil,
    reusing resize: PendingAnchor? = nil
  ) {
    let window = target.window
    // Layouts align tiles themselves. Rounding outward would grow fractional floats.
    let goal = target.frame
    var move = WindowMotion(start: frame, goal: goal, began: now)
    if let previous = motion[window], applied[window] == frame {
      if previous.goal == goal { move = previous }
      // A cancelled motion cannot be resurrected by an already prepared pass.
      move.resize = previous.resize == resize ? resize : nil
    }
    // A sibling's correction can reuse a live resize. It is still the first attempt.
    move.retrying = move.resize == nil && report.retrying.contains(window)
    // Leave the last point of an active resize to its normal completion tick.
    if animated, !Self.same(frame, goal) || move.resize != nil,
      client.isAvailable(window.pid), !isSettled(window, goal: goal, frame: frame)
    {
      move.interval = interval
      motion[window] = move
      applied[window] = frame
      uncertain[window] = nil
      settled[window] = nil
      report.outcomes[window] = .animating
    } else {
      finish(window, move, from: frame, client: client, report: &report)
    }
  }

  public var isAnimating: Bool { !motion.isEmpty }

  /// One worker timer serves the fastest active display. Slower tiles sample their own cadence.
  package var motionInterval: Double? { motion.values.lazy.map { $0.interval ?? 1.0 / 60 }.min() }

  /// Ignore animation feedback locally, but let a hand drag take over from the live frame.
  package func isMotionEcho(
    pid: Int32, buttonDown: @autoclosure () -> Bool, matches: (WindowID) -> Bool
  ) -> Bool {
    isAnimating && !buttonDown() && motion.keys.contains { $0.pid == pid && matches($0) }
  }

  /// The logical frame for a resize, floating layout or recovery record, never a slide offset.
  public func destination(_ window: WindowID) -> CGRect? { motion[window]?.goal }

  func pendingResize(_ window: WindowID) -> PendingAnchor? { motion[window]?.resize }

  /// A tolerated readback can still be an ignored resize. A drag already at its goal is not.
  private func ignored(_ resize: PendingAnchor, from start: CGRect) -> Bool {
    guard let clamp = settled[resize.window], let actual = applied[resize.window] else {
      return false
    }
    return resize.changedSize(from: actual, to: clamp.target)
      && !resize.changedSize(from: start, to: actual)
  }

  public mutating func cancelMotion(_ window: WindowID) { motion[window] = nil }

  /// Unlike a drag or a replacement layout, losing a resize target leaves its neighbours
  /// arranged around an unconfirmed anchor.
  package mutating func cancelMotion(_ window: WindowID, report: inout FrameReport) {
    guard let move = motion.removeValue(forKey: window), move.resize != nil, !move.retrying else {
      return
    }
    report.interrupted.insert(window)
  }

  public mutating func cancelAllMotion() { motion.removeAll() }

  /// At most one verified intermediate write per window. Only a final target may teach
  /// a minimum or trigger retries. A clamp skips straight to that final target.
  /// Read monotonic time again after blocking AX work, not once for the whole batch.
  public mutating func advance(
    now: @autoclosure () -> Double, client: some FrameClient, report: inout FrameReport,
    finish: Bool = false, dragging: WindowID? = nil, canMove: (WindowID) -> Bool = { _ in true }
  ) {
    for (window, move) in motion {
      guard var frame = applied[window], window != dragging else {
        motion[window] = nil
        continue
      }
      let sampled = now()
      var next = finish ? move.goal : move.frame(at: sampled)
      guard client.isAvailable(window.pid) else {
        stop(window, move, error: .unresponsive, report: &report)
        continue
      }
      if next == frame && next != move.goal { continue }
      // Eligibility itself can time out and put every sibling into cooldown.
      let eligible = canMove(window)
      guard client.isAvailable(window.pid) else {
        stop(window, move, error: .unresponsive, report: &report)
        continue
      }
      guard eligible else {
        cancelMotion(window, report: &report)
        continue
      }
      if next != move.goal, let interval = move.interval {
        let ready = now()
        if ready - sampled >= interval {
          next = move.frame(at: ready)
          if next == frame && next != move.goal { continue }
        }
      }
      if next != move.goal {
        switch write(next, from: frame, to: window, client: client, report: &report) {
        case .failure(let error):
          stop(window, move, error: error, report: &report)
          continue
        case .success(let actual):
          applied[window] = actual
          if Self.same(actual, next) { continue }
          frame = actual
        }
      }
      self.finish(window, move, from: frame, client: client, report: &report)
    }
    // A later write can stall a sibling that already advanced on this tick.
    if !motion.isEmpty && report.outcomes.values.contains(.failed(.unresponsive)) {
      for (window, move) in motion where !client.isAvailable(window.pid) {
        stop(window, move, error: .unresponsive, report: &report)
      }
    }
  }

  private mutating func stop(
    _ window: WindowID, _ move: WindowMotion, error: FrameError, report: inout FrameReport
  ) {
    motion[window] = nil
    report.outcomes[window] = .failed(error)
    if !move.retrying { report.interrupted.insert(window) }
  }

  private mutating func finish(
    _ window: WindowID, _ move: WindowMotion, from frame: CGRect, client: some FrameClient,
    report: inout FrameReport
  ) {
    let animated = motion.removeValue(forKey: window) != nil
    apply(
      window, goal: move.goal, from: frame, client: client, report: &report,
      retrying: move.retrying)
    // Keep a learned minimum, but a refused correction cannot schedule another pass.
    if move.retrying { report.raisedMinimums.remove(window) }
    if case .failed(let error) = report.outcomes[window] {
      if !move.retrying && (animated || error == .unresponsive) {
        report.interrupted.insert(window)
      }
    } else if let resize = move.resize {
      if ignored(resize, from: frame) {
        if !move.retrying { report.interrupted.insert(window) }
      } else {
        report.completedResizes.append(resize)
      }
    }
  }

  private func isSettled(_ window: WindowID, goal: CGRect, frame: CGRect) -> Bool {
    guard let s = settled[window] else { return false }
    return s.target == goal && Self.same(s.actual, frame)
  }

  private mutating func write(
    _ target: CGRect, from frame: CGRect, to window: WindowID, client: some FrameClient,
    report: inout FrameReport
  ) -> Result<CGRect, FrameError> {
    report.writes += 1
    let written = client.setFrame(target, current: frame, of: window).flatMap {
      client.frame(of: window)
    }
    if case .failure = written { uncertain[window] = (frame, target) }
    return written
  }

  private mutating func apply(
    _ window: WindowID, goal: CGRect, from initial: CGRect, client: some FrameClient,
    report: inout FrameReport, retrying: Bool
  ) {
    var frame = initial
    // A one-point gap edit is a new target, not rounding noise from the previous write.
    if frame == goal || isSettled(window, goal: goal, frame: frame) {
      if frame == goal { settled[window] = nil }
      settle(window, at: frame, &report, .unchanged)
      return
    }
    guard client.isAvailable(window.pid) else {
      report.outcomes[window] = .failed(.unresponsive)
      return
    }
    var previousSize = initial.size
    for _ in 0..<Self.maxAttempts {
      switch write(goal, from: frame, to: window, client: client, report: &report) {
      case .failure(let error):
        fail(window, error, &report)
        return
      case .success(let readback):
        previousSize = frame.size
        frame = readback
        if Self.same(frame, goal) {
          settled[window] = frame == goal ? nil : Settled(target: goal, actual: frame)
          settle(window, at: frame, &report, .moved)
          return
        }
      }
    }
    // A size still changing between writes is not evidence of a minimum.
    if frame.size != previousSize {
      if !retrying { report.interrupted.insert(window) }
      settle(window, at: frame, &report, .clamped(frame))
      return
    }
    clamp(window, goal: goal, actual: frame, &report)
  }

  /// The frame Ballast last verified for `window`, cleared once the user moves it.
  public func applied(_ window: WindowID) -> CGRect? { applied[window] }

  // A fresh read resolves the write, but the window may still be a strip without a new tile.
  private mutating func observed(_ window: WindowID, at frame: CGRect) {
    if uncertain[window] != nil { uncertain[window] = (frame, nil) }
  }

  /// Classifies a moved or resized notification. A hand drag clears what Ballast assumed
  /// about the window, so the next pass judges it afresh.
  public mutating func note(_ window: WindowID, frame: CGRect) -> FrameChange {
    observed(window, at: frame)
    if let mine = applied[window], Self.same(mine, frame) { return .own }
    motion[window] = nil
    applied[window] = nil
    resetMinimum(for: window)
    return .user
  }

  /// Allow a new layout to retry even the exact target that previously clamped.
  public mutating func resetMinimum(for window: WindowID) {
    settled[window] = nil
    learnedMinimums[window] = nil
  }

  /// Drops everything known about a closed window.
  public mutating func forget(_ window: WindowID) {
    motion[window] = nil
    resetMinimum(for: window)
    applied[window] = nil
    uncertain[window] = nil
  }

  private func fail(_ window: WindowID, _ error: FrameError, _ report: inout FrameReport) {
    report.outcomes[window] = .failed(error)
  }

  private mutating func settle(
    _ window: WindowID, at frame: CGRect, _ report: inout FrameReport, _ outcome: FrameOutcome
  ) {
    applied[window] = frame
    uncertain[window] = nil
    report.outcomes[window] = outcome
  }

  private mutating func clamp(
    _ window: WindowID, goal: CGRect, actual: CGRect, _ report: inout FrameReport
  ) {
    settled[window] = Settled(target: goal, actual: actual)
    let width = actual.width > goal.width + Self.tolerance ? actual.width : 0
    let height = actual.height > goal.height + Self.tolerance ? actual.height : 0
    if raiseMinimum(for: window, to: CGSize(width: width, height: height)) {
      report.raisedMinimums.insert(window)
    }
    settle(window, at: actual, &report, .clamped(actual))
  }

  @discardableResult
  package mutating func raiseMinimum(for window: WindowID, to size: CGSize) -> Bool {
    let known = learnedMinimums[window] ?? .zero
    guard size.width > known.width || size.height > known.height else { return false }
    learnedMinimums[window] = CGSize(
      width: max(known.width, size.width), height: max(known.height, size.height))
    return true
  }
}
