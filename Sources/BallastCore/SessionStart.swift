import Foundation

/// Whether Ballast may manage windows, decided from its files before any window moves. While
/// held, Ballast tiles, hides and adopts nothing and writes neither file, so the last good
/// session's Spaces, window order and hidden-window records survive until a repair.
public enum SessionStart: Equatable, Sendable {
  /// Manage, starting from what the last session left.
  case manage(RecoveryState)
  /// Manage nothing: why, and how to get out of it.
  case hold(String)

  /// The launch decision. A missing configuration is a genuine first run: the defaults are
  /// written and managed. One that exists but cannot be read, parsed or supported holds, as
  /// does a recovery state that cannot be read.
  public static func launch(
    _ config: inout ConfigurationStore, recovery: RecoveryStore
  ) -> SessionStart {
    do {
      try config.load()
    } catch {
      return .hold(
        "Not managing windows: \(config.url.path) could not be loaded. "
          + "Fix it, then choose Reload Config.\n\(error)")
    }
    return resume(recovery)
  }

  /// Reload Config while held. Manages only once the file is valid, the recovery state reads
  /// and the file lists every Space the recovery state still holds windows in; only then is
  /// the file accepted into `config`. A missing file holds: it is not a first run.
  public static func reload(
    _ config: inout ConfigurationStore, recovery: RecoveryStore
  ) -> SessionStart {
    let file: ConfigurationStore.File
    do {
      file = try config.read()
    } catch {
      return .hold(
        "Not managing windows: \(config.url.path) could not be loaded. "
          + "Fix it, then choose Reload Config.\n\(error)")
    }
    let start = resume(recovery)
    guard case .manage(let state) = start else { return start }
    let missing = state.missingSpaces(in: file.configuration)
    guard missing.isEmpty else {
      let ids = missing.map(String.init).joined(separator: ", ")
      return .hold(
        "Not managing windows: \(config.url.path) has no Space with id \(ids), which "
          + "still \(missing.count == 1 ? "holds" : "hold") windows from the last session. "
          + "Add \(missing.count == 1 ? "it" : "them") back, then choose Reload Config.")
    }
    do {
      try config.accept(file)
    } catch {
      return .hold(
        "Not managing windows: \(config.url.path) could not be upgraded. "
          + "Fix it, then choose Reload Config.\n\(error)")
    }
    return .manage(state)
  }

  /// Whether observation may start; checked each time it does. Windows must be identifiable
  /// and the recovery state must read. Unidentifiable windows hold without reading the state.
  public static func resume(_ recovery: RecoveryStore, identifies: Bool = true) -> SessionStart {
    guard identifies else { return .hold(unidentifiable) }
    do {
      return .manage(try recovery.load())
    } catch {
      return .hold(
        "Not managing windows: \(error). "
          + "Repair the file or move it aside, then choose Reload Config.")
    }
  }
}
