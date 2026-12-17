/// App-level trouble Ballast already knows about, keyed by identity: owners cooling down after
/// a timeout, and windows that may still be hidden. The menu and the diagnostic report both
/// read this one value, so they cannot disagree.
public struct TroubleState: Equatable, Sendable {
  /// Owners cooling down, by pid, with their app name. Two apps sharing a name stay two.
  public var unresponsive: [Int32: String]
  /// Windows that may still be hidden, each once, with their app name.
  public var unresolved: [WindowID: String]
  /// Failed pause restores awaiting the first observer snapshot after Resume Tiling.
  public var restoresToCheck = 0

  public init(unresponsive: [Int32: String] = [:], unresolved: [WindowID: String] = [:]) {
    self.unresponsive = unresponsive
    self.unresolved = unresolved
  }

  /// Built from state already held; no owner is asked anything.
  /// - Parameters:
  ///   - cooling: owners `OwnerGate` is leaving alone.
  ///   - concealer: its uncertain hides count; verified parking is intentional and does not.
  ///   - pending: windows that are back but whose earlier-session hide is not taken over yet.
  ///   - stranded: hidden windows a shown Space should be showing.
  ///   - runningName: the system's name for a running app, used when Ballast does not observe it.
  ///   - name: an observed app's name, for the menu only; nil when Ballast does not observe it.
  ///     A synthetic `pid N` name counts as unnamed for cooling owners.
  public init(
    cooling: [Int32], concealer: Concealer, pending: [WindowID], stranded: [WindowID] = [],
    runningName: (Int32) -> String? = { _ in nil }, name: (Int32) -> String?
  ) {
    self.init()
    for pid in cooling where pid > 0 {  // pid 0 is the system-wide owner
      let observed = name(pid).flatMap { $0 == "pid \(pid)" ? nil : $0 }
      if let known = observed ?? runningName(pid) { unresponsive[pid] = known }
    }
    func windowApp(_ pid: Int32) -> String { name(pid) ?? runningName(pid) ?? "pid \(pid)" }
    for (id, hide) in concealer.concealed where hide.method == .unverified {
      unresolved[id] = windowApp(id.pid)
    }
    for id in pending + stranded { unresolved[id] = windowApp(id.pid) }
  }
}

/// The menu's notices for app-level trouble while Accessibility is on: an app that stopped
/// answering, and windows Ballast hid but could not verify back on screen. Built only from
/// state Ballast already holds, so showing it never asks an app anything or prompts. Names
/// are app names, never window titles. Each condition is one notice however often it
/// repeats, and a notice ends as soon as its condition does.
public enum AppTrouble {
  /// Apps named in one notice before the rest are counted.
  static let namedLimit = 3

  /// - Parameter access: while not running, observation is off and any app state is stale,
  ///   so the permission guidance is the whole story.
  public static func notices(access: ManagerState, trouble: TroubleState) -> [String] {
    guard access == .running else { return [] }
    var notices: [String] = []
    if trouble.restoresToCheck > 0 {
      notices.append("Checking windows that Ballast couldn’t restore.")
    }
    if !trouble.unresponsive.isEmpty {
      notices.append(
        "Not responding: \(names(trouble.unresponsive.values)). "
          + "Ballast leaves it alone and retries by itself.")
    }
    if !trouble.unresolved.isEmpty {
      let count = trouble.unresolved.count
      notices.append(
        "\(count) window\(count == 1 ? "" : "s") from \(names(trouble.unresolved.values)) "
          + "may still be hidden. Choose Retry Restore.")
    }
    return notices
  }

  private static func names(_ apps: some Sequence<String>) -> String {
    let unique = Set(apps).sorted()
    guard unique.count > namedLimit else { return unique.joined(separator: ", ") }
    return unique.prefix(namedLimit).joined(separator: ", ")
      + " and \(unique.count - namedLimit) more"
  }
}
