import BallastCore
import CoreGraphics
import Foundation

/// Moves windows exactly where asked, except as scripted: a window in `writes` accepts that
/// many moves, then refuses; one in `unreadable` times out on reads. Every accepted move is
/// logged.
final class ScriptedClient: ConcealClient {
  var frames: [WindowID: CGRect]
  var writes: [WindowID: Int] = [:]
  var redirectNext: [WindowID: CGRect] = [:]
  var unreadable: Set<WindowID> = []
  /// Reads of just AXMinimized fail with `.rejected`; frames stay readable.
  var minimizedRejected: Set<WindowID> = []
  var minimized: Set<WindowID> = []
  var allowUnminimize = false
  private(set) var moved: [WindowID] = []
  var beforeWrite: ((WindowID) -> Void)?

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    if unreadable.contains(window) { return .failure(.unresponsive) }
    return frames[window].map { .success($0) } ?? .failure(.rejected)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    beforeWrite?(window)
    if let left = writes[window] {
      guard left > 0 else { return .failure(.rejected) }
      writes[window] = left - 1
    }
    frames[window] = redirectNext.removeValue(forKey: window) ?? target
    moved.append(window)
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    if minimizedRejected.contains(window) { return .failure(.rejected) }
    if unreadable.contains(window) { return .failure(.unresponsive) }
    return .success(minimized.contains(window))
  }
  func unminimize(_ window: WindowID) -> Result<Void, FrameError> {
    beforeWrite?(window)
    guard allowUnminimize else { return .failure(.rejected) }
    minimized.remove(window)
    return .success(())
  }
}

/// `CompareDesktop` for tests: windows are named by pid and number, the
/// recovery state goes to a `RecoveryStore` in a fresh temporary directory, and activations
/// and starts are recorded. `failSaves` refuses writes; `displaysChange` stops a switch
/// before its first move, as a display change does.
final class TestDesktop<Client: ConcealClient>: CompareDesktop {
  let client: Client
  var screens: [ScreenArea]
  var carried = Recovery()
  var hiddenApps: Set<Int32> = []
  let store: RecoveryStore
  private let directory: URL
  var failSaves = false
  var failSaveAt: Int?
  var unnameable: Set<WindowID> = []
  var displaysChange = false
  /// Every state written, in order.
  private(set) var written: [RecoveryState] = []
  private(set) var activated: [WindowID] = []
  private(set) var failedMoves = 0
  /// Every reserved comparison source, in order; nil when released.
  private(set) var reserved: [WindowFrame?] = []

  init(_ client: Client, screens: [ScreenArea]) {
    self.client = client
    self.screens = screens
    directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    store = RecoveryStore(url: directory.appending(path: "recovery.json"))
  }

  deinit { try? FileManager.default.removeItem(at: directory) }

  func key(_ window: WindowID) -> WindowKey? {
    guard !unnameable.contains(window) else { return nil }
    return WindowKey(pid: window.pid, started: 1, number: window.number)
  }
  /// Fullscreen windows and windows of apps the user hid: never hidden by Ballast.
  var unconcealable: Set<WindowID> = []
  func isConcealable(_ window: WindowID) -> Bool {
    !unconcealable.contains(window) && !isAppHidden(window.pid)
  }
  func isAppHidden(_ pid: Int32) -> Bool { hiddenApps.contains(pid) }
  func destination(of window: WindowID) -> CGRect? { nil }

  func persist(_ state: RecoveryState) -> Bool {
    guard !failSaves, written.count != failSaveAt, (try? store.save(state)) != nil else {
      return false
    }
    written.append(state)
    return true
  }

  func willMove(
    hiding outgoing: [WindowID], showing incoming: [WindowID], from before: [WindowFrame],
    to after: [WindowFrame]
  ) -> Bool { !displaysChange }

  func moveFailed() { failedMoves += 1 }
  func setReservedSource(_ source: WindowFrame?) { reserved.append(source) }
  func activate(_ window: WindowID) -> Bool {
    activated.append(window)
    return true
  }
}
