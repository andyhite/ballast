import BallastCore
import CoreGraphics
import Foundation

/// Moves windows exactly where asked, except as scripted: a window in `writes` accepts that
/// many moves, then refuses; one in `unreadable` times out on reads. One in `ignoresMoves`
/// accepts a move but stays put, and one in `blindAfterMove` times out on frame reads after
/// an accepted move until `frameTimeouts` is cleared. `minimizedAnswers` answers a window's
/// minimized checks in turn, the last one repeating. `onWrite` sees each move before it
/// happens. Every accepted move is logged.
final class ScriptedClient: ConcealClient {
  var frames: [WindowID: CGRect]
  var writes: [WindowID: Int] = [:]
  var redirectNext: [WindowID: CGRect] = [:]
  var unreadable: Set<WindowID> = []
  /// Reads of just AXMinimized fail with `.rejected`; frames stay readable.
  var minimizedRejected: Set<WindowID> = []
  var minimized: Set<WindowID> = []
  var ignoresMoves: Set<WindowID> = []
  var clamped: [WindowID: CGRect] = [:]
  var blindAfterMove: Set<WindowID> = []
  var frameTimeouts: Set<WindowID> = []
  var minimizedAnswers: [WindowID: [Bool]] = [:]
  var onWrite: (WindowID) -> Void = { _ in }
  private(set) var moved: [WindowID] = []
  var beforeWrite: ((WindowID) -> Void)?
  var onRead: ((WindowID) -> Void)?

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    onRead?(window)
    if unreadable.contains(window) || frameTimeouts.contains(window) {
      return .failure(.unresponsive)
    }
    return frames[window].map { .success($0) } ?? .failure(.rejected)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    beforeWrite?(window)
    if let left = writes[window] {
      guard left > 0 else { return .failure(.rejected) }
      writes[window] = left - 1
    }
    onWrite(window)
    if blindAfterMove.contains(window) { frameTimeouts.insert(window) }
    guard !ignoresMoves.contains(window) else { return .success(()) }
    frames[window] = redirectNext.removeValue(forKey: window) ?? clamped[window] ?? target
    moved.append(window)
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    onRead?(window)
    if minimizedRejected.contains(window) { return .failure(.rejected) }
    if unreadable.contains(window) { return .failure(.unresponsive) }
    guard var answers = minimizedAnswers[window], let answer = answers.first else {
      return .success(minimized.contains(window))
    }
    if answers.count > 1 {
      answers.removeFirst()
      minimizedAnswers[window] = answers
    }
    return .success(answer)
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
  var applier = FrameApplier()
  func learnComparisonMinimum(_ window: WindowID, size: CGSize) {
    applier.raiseMinimum(for: window, to: size)
  }
  var hiddenApps: Set<Int32> = []
  let store: RecoveryStore
  private let directory: URL
  var failSaves = false
  var failSaveAt: Int?
  var checkpoint: RecoveryCheckpoint?
  private(set) var constructions = 0
  var unnameable: Set<WindowID> = []
  var savedKeys: [WindowID: WindowKey] = [:]
  private(set) var missingKeys: [WindowID] = []
  func missingRecoveryKey(_ window: WindowID) { missingKeys.append(window) }
  var recoveryHost: (WindowID) -> WindowID? = { $0 }
  var displaysChange = false
  var comparisonFocus: WindowID?
  func isCurrent() -> Bool { !displaysChange }
  /// Every state written, in order.
  private(set) var written: [RecoveryState] = []
  private(set) var activated: [WindowID] = []
  private(set) var released: [[WindowID]] = []
  var refusesFocus = false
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
    guard !unnameable.contains(window), let host = recoveryHost(window) else { return nil }
    return WindowKey(pid: host.pid, started: 1, number: host.number)
  }
  /// Windows excluded from moves, including those still owned by recovery.
  var unconcealable: Set<WindowID> = []
  func canRecordHide(_ window: WindowID) -> Bool {
    guard let key = key(window), !unconcealable.contains(window) else { return false }
    return !carried.leftover.hidden.contains { $0.window == key }
  }
  var fullscreen: Set<WindowID> = []
  var placement: ((WindowID) -> Result<Bool, FrameError>)?
  func desktopPlacement(_ window: WindowID) -> Result<Bool, FrameError> {
    guard !fullscreen.contains(window), !isAppHidden(window.pid) else { return .success(false) }
    return placement?(window) ?? .success(true)
  }
  func isAppHidden(_ pid: Int32) -> Bool { hiddenApps.contains(pid) }
  var destinations: [WindowID: CGRect] = [:]
  func destination(of window: WindowID) -> CGRect? { destinations[window] }

  func persist(_ state: RecoveryState) -> Bool {
    constructions += 1
    func write() throws {
      guard !failSaves, written.count != failSaveAt else { throw CocoaError(.fileWriteUnknown) }
      try store.save(state)
      written.append(state)
    }
    do {
      if let checkpoint {
        try checkpoint.persist(state, write: write)
      } else {
        try write()
      }
      return true
    } catch {
      return false
    }
  }

  func willMove(
    hiding outgoing: [WindowID], showing incoming: [WindowID], from before: [WindowFrame],
    to after: [WindowFrame]
  ) -> Bool { !displaysChange }

  func moveFailed() { failedMoves += 1 }
  func setReservedSource(_ source: WindowFrame?) { reserved.append(source) }
  var beforeActivation: (() -> Void)?
  func activate(_ window: WindowID, confirming current: @escaping () -> Bool) -> Bool {
    beforeActivation?()
    return current() && activate(window)
  }

  func releaseFocus(from parked: [WindowID]) -> WindowID? {
    if refusesFocus { return parked.first }
    released.append(parked)
    return nil
  }

  func activate(_ window: WindowID) -> Bool {
    guard !refusesFocus else { return false }
    activated.append(window)
    return true
  }
}

/// The observer's per-app routes behind `WindowTracking`: the real path to names, rename and quit.
struct TrackedApps: WindowTracking {
  private var apps: [Int32: NativeTabRouting<String>] = [:]

  func name(of window: WindowID) -> WindowName? { apps[window.pid]?.name(of: window) }

  func isPresent(_ window: WindowID) -> Bool { apps[window.pid]?.listed.contains(window) ?? false }

  @discardableResult
  mutating func reconcile(
    pid: Int32, listed: [WindowID]?, alive: Set<WindowID>?, replaced: Set<WindowID> = [],
    afterPause: Bool = false
  ) -> WindowDelta {
    apps[pid, default: NativeTabRouting(pid: pid)].reconcile(
      listed: listed, alive: alive, replaced: replaced, afterPause: afterPause
    ) { _ in nil }.delta
  }

  @discardableResult
  mutating func rename(_ name: WindowName, to input: String?) -> Bool {
    apps[name.window.pid]?.rename(name, to: input) ?? false
  }

  @discardableResult
  mutating func terminate(_ pid: Int32) -> WindowDelta { apps[pid]?.terminate() ?? WindowDelta() }
}
