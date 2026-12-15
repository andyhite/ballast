/// The menu's notices for app-level trouble while Accessibility is on: an app that stopped
/// answering, and windows Ballast hid but could not verify back on screen. Built only from
/// state Ballast already holds, so showing it never asks an app anything or prompts. Names
/// are app names, never window titles. Each condition is one notice however often it
/// repeats, and a notice ends as soon as its condition does.
public enum AppTrouble {
  /// Apps named in one notice before the rest are counted.
  static let namedLimit = 3

  /// - Parameters:
  ///   - access: while not running, observation is off and any app state is stale, so the
  ///     permission guidance is the whole story.
  ///   - unresponsive: apps Ballast is leaving alone after a timeout.
  ///   - unresolved: one app name per window that may still be hidden.
  public static func notices(
    access: ManagerState, unresponsive: [String], unresolved: [String]
  ) -> [String] {
    guard access == .running else { return [] }
    var notices: [String] = []
    if !unresponsive.isEmpty {
      notices.append(
        "Not responding: \(names(unresponsive)). Ballast leaves it alone and retries by itself.")
    }
    if !unresolved.isEmpty {
      let count = unresolved.count
      notices.append(
        "\(count) window\(count == 1 ? "" : "s") from \(names(unresolved)) may still be hidden. "
          + "Choose Show All Windows.")
    }
    return notices
  }

  private static func names(_ apps: [String]) -> String {
    let unique = Set(apps).sorted()
    guard unique.count > namedLimit else { return unique.joined(separator: ", ") }
    return unique.prefix(namedLimit).joined(separator: ", ")
      + " and \(unique.count - namedLimit) more"
  }
}
