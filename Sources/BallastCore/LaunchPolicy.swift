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
  ///   - runningPIDs: every process with Ballast's bundle identifier, in launch order,
  ///     possibly including `ownPID`.
  public static func decide(ownPID: Int32, runningPIDs: [Int32]) -> LaunchDecision {
    guard let existing = runningPIDs.first(where: { $0 != ownPID }) else { return .run }
    return .yield(to: existing)
  }
}
