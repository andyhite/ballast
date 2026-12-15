import Foundation

/// Whether Ballast may manage windows, decided from its files before any window moves. While
/// held, Ballast tiles, hides and adopts nothing and writes neither file, so the last good
/// session's Spaces, window order and hidden-window records survive until a repair.
///
/// Every start (launch, Reload Config while held, and each time observation starts, as after
/// permission returns) decides the same way: a saved window still counts unless it is
/// verifiably gone (`WindowKey.isClosed` against `started` and `alive`); an unreadable
/// window list proves nothing, so nothing is excluded then.
public enum SessionStart: Equatable, Sendable {
  /// Manage, starting from what the last session left, less windows verifiably gone.
  case manage(RecoveryState)
  /// Manage nothing: why, and how to get out of it.
  case hold(String)

  /// The launch decision. A missing configuration with no surviving session is a genuine
  /// first run: the defaults are written and managed. A missing one next to a session that
  /// still holds windows is not, so nothing is written. One that exists but cannot be read,
  /// parsed or supported holds, as does one without a Space the session still holds windows
  /// in, or a recovery state that cannot be read.
  public static func launch(
    _ config: inout ConfigurationStore, recovery: RecoveryStore,
    started: (Int32) -> Double? = { _ in nil }, alive: Set<WindowID>? = nil
  ) -> SessionStart {
    if !FileManager.default.fileExists(atPath: config.url.path) {
      let start = resume(recovery, started: started, alive: alive)
      guard case .manage(let state) = start else { return start }
      if state.holdsWindows {
        return .hold(
          "Not managing windows: \(config.url.path) is missing, but the last session still "
            + "has windows in its Spaces. Put the file back, then choose Reload Config. To "
            + "start over with the default Spaces instead, choose Restore Hidden Windows, quit "
            + "Ballast, move \(recovery.url.path) aside and open Ballast again.")
      }
    }
    do {
      try config.load()
    } catch {
      return .hold(
        "Not managing windows: \(config.url.path) could not be loaded. "
          + "Fix it, then choose Reload Config.\n\(error)")
    }
    return resume(recovery, config: config.active, file: config.url, started: started, alive: alive)
  }

  /// Reload Config while held. Manages only once the file is valid, the recovery state reads
  /// and the file lists every Space the recovery state still holds windows in; only then is
  /// the file accepted into `config`. A missing file holds: it is not a first run.
  public static func reload(
    _ config: inout ConfigurationStore, recovery: RecoveryStore,
    started: (Int32) -> Double? = { _ in nil }, alive: Set<WindowID>? = nil
  ) -> SessionStart {
    let file: ConfigurationStore.File
    do {
      file = try config.read()
    } catch {
      return .hold(
        "Not managing windows: \(config.url.path) could not be loaded. "
          + "Fix it, then choose Reload Config.\n\(error)")
    }
    let start = resume(
      recovery, config: file.configuration, file: config.url, started: started, alive: alive)
    guard case .manage = start else { return start }
    do {
      try config.accept(file)
    } catch {
      return .hold(
        "Not managing windows: \(config.url.path) could not be upgraded. "
          + "Fix it, then choose Reload Config.\n\(error)")
    }
    return start
  }

  /// Whether observation may start; checked each time it does. Windows must be identifiable,
  /// the recovery state must read and `config` (at `file`), when given, must list every
  /// Space that still holds a saved window. Unidentifiable windows hold without reading the
  /// state.
  public static func resume(
    _ recovery: RecoveryStore, config: Configuration? = nil,
    file: URL = ConfigurationStore.defaultURL, identifies: Bool = true,
    started: (Int32) -> Double? = { _ in nil }, alive: Set<WindowID>? = nil
  ) -> SessionStart {
    guard identifies else { return .hold(unidentifiable) }
    var state: RecoveryState
    do {
      state = try recovery.load()
    } catch {
      return .hold(
        "Not managing windows: \(error). "
          + "Repair the file or move it aside, then choose Reload Config.")
    }
    state.forget { $0.isClosed(started: started, alive: alive) }
    if let missing = config.map(state.missingSpaces(in:)), !missing.isEmpty {
      let ids = missing.map(String.init).joined(separator: ", ")
      let one = missing.count == 1
      return .hold(
        "Not managing windows: \(file.path) has no Space with id \(ids), which still "
          + "\(one ? "holds" : "hold") windows from the last session. Add \(one ? "it" : "them") "
          + "back, then choose Reload Config. To remove \(one ? "it" : "them") after that, use "
          + "Settings, which asks where the windows go.")
    }
    return .manage(state)
  }
}
