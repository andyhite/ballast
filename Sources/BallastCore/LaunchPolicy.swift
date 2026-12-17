import Foundation

/// Ballast's stable app identity. Accessibility grants are keyed to it.
public enum AppIdentity {
  public static let bundleIdentifier = "io.github.andyhite.ballast"
}

/// What a newly started Ballast process does when another copy may already run.
public enum LaunchDecision: Equatable, Sendable {
  /// No other Ballast is running: this process becomes the manager.
  case run
  /// Another Ballast already manages windows: hand off to it and exit.
  case yield(to: Int32)
}

/// Decides single-instance launches. Pure so it is testable without AppKit.
public enum LaunchPolicy {
  /// - Parameters:
  ///   - ownPID: the process making the decision.
  ///   - running: every process with Ballast's bundle identifier and its LaunchServices launch
  ///     date, in any order, possibly including `ownPID`.
  ///
  /// The earliest copy runs and the rest yield to it, so two copies started together agree on
  /// one survivor. Equal dates fall back to the PID.
  ///
  /// A copy with no launch date (the binary run directly) counts as the earliest. It only joins
  /// the list after it has made its own decision, so one that is listed is already managing
  /// windows, and one that is deciding never sees itself and yields to any copy that is listed.
  public static func decide(
    ownPID: Int32, running: [(pid: Int32, launched: Date?)]
  ) -> LaunchDecision {
    let earliest = running.min {
      ($0.launched ?? .distantPast, $0.pid) < ($1.launched ?? .distantPast, $1.pid)
    }
    guard let earliest, earliest.pid != ownPID else { return .run }
    return .yield(to: earliest.pid)
  }
}
