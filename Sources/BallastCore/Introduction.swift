import Foundation

/// Whether the first-launch welcome guide has been dealt with. Kept in its own file, apart from
/// the configuration and recovery state, so editing, resetting or replacing either never
/// brings the guide back and finishing the guide never touches them.
public struct Introduction: Sendable {
  public enum Outcome: String, Codable, Sendable {
    case finished
    /// Dismissed before the last step, by Skip, Escape or the close button.
    case skipped
    /// Ballast was already set up when the guide first existed; it is never shown for them.
    case existingInstall
    /// Opened on a first launch and not yet closed. The launch may have ended there, so the
    /// next launch shows the guide again.
    case shown
  }

  public static var defaultURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "Library/Application Support/Ballast/introduction.json")
  }

  private struct Record: Codable {
    var outcome: Outcome
  }

  private enum State {
    case missing
    case shown
    case completed
    /// Present but not a record this Ballast understands. Left as it is, and never shown over.
    case unreadable
  }

  public let url: URL

  public init(url: URL = defaultURL) { self.url = url }

  /// Whether this launch opens the guide: only for a genuinely new installation that has not
  /// completed it. An existing installation (one whose configuration or recovery file was
  /// there before this launch) is recorded as such and never sees it, so an upgrade is silent.
  /// A new one is recorded as shown, because its first launch writes the configuration and
  /// would otherwise look like an existing installation if it ends with the guide still open.
  /// Call before the configuration is loaded, since loading writes the defaults.
  public func shouldShowOnLaunch(existingInstall: Bool) -> Bool {
    switch state() {
    case .shown: return true
    case .completed, .unreadable: return false
    case .missing:
      try? write(existingInstall ? .existingInstall : .shown)
      return !existingInstall
    }
  }

  /// Records the first way the guide ended; later calls, such as closing a reopened guide, keep
  /// the original. An unreadable record is not replaced.
  public func complete(_ outcome: Outcome) throws {
    switch state() {
    case .missing, .shown: try write(outcome)
    case .completed, .unreadable: break
    }
  }

  private func write(_ outcome: Outcome) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(Record(outcome: outcome)).write(to: url, options: .atomic)
  }

  private func state() -> State {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return .missing
    } catch {
      return .unreadable
    }
    guard let record = try? JSONDecoder().decode(Record.self, from: data) else {
      return .unreadable
    }
    return record.outcome == .shown ? .shown : .completed
  }
}
