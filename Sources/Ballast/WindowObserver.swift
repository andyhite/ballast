import AppKit
import ApplicationServices
import BallastCore
import os

/// Private but stable since 10.x; maps an AX window to its window-server number without SIP changes.
@_silgen_name("_AXUIElementGetWindow")
private func axWindowNumber(_ element: AXUIElement, _ number: UnsafeMutablePointer<CGWindowID>)
  -> AXError

let windowLog = Logger(subsystem: AppIdentity.bundleIdentifier, category: "windows")

/// A regular app as seen from the main thread when it launched.
struct ObservedApp: Sendable {
  let pid: pid_t
  let name: String
}

/// One tracked window, for the menu.
struct WindowSummary: Sendable, Identifiable, Equatable {
  let id: WindowID
  let app: String
  let listed: Bool
  let concealed: Bool
}

/// One Space, for the menu.
struct SpaceSummary: Sendable, Identifiable, Equatable {
  let id: SpaceID
  let name: String
  let shown: Bool
  let layout: LayoutName
}

/// What the menu shows.
struct ObserverState: Sendable, Equatable {
  var windows: [WindowSummary] = []
  var spaces: [SpaceSummary] = []
}

/// Owns every Accessibility call on a dedicated thread with its own run loop, so an unresponsive
/// app can delay only this thread (bounded by the messaging timeout), never the menu.
/// All mutable state is touched only on that thread.
final class WindowObserver: @unchecked Sendable {
  private static let messagingTimeout: Float = 1
  private static let reconcileInterval: CFTimeInterval = 2
  private static let appNotifications = [
    kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
    kAXApplicationHiddenNotification, kAXApplicationShownNotification,
  ]
  private static let windowNotifications = [
    kAXUIElementDestroyedNotification, kAXMovedNotification, kAXResizedNotification,
    kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
  ]

  private final class App {
    let info: ObservedApp
    let element: AXUIElement
    let observer: AXObserver
    /// When the process started; names its windows across Ballast sessions.
    let started: Double?
    var windows: [WindowID: AXUIElement] = [:]

    init(info: ObservedApp, element: AXUIElement, observer: AXObserver) {
      self.info = info
      self.element = element
      self.observer = observer
      started = WindowObserver.processStart(info.pid)
    }
  }

  private let onChange: @Sendable (ObserverState) -> Void
  /// The last tile pass or Space switch, in words; a failed switch says why.
  private let onReport: @Sendable (String) -> Void
  private let ownPID = ProcessInfo.processInfo.processIdentifier
  private var runLoop: CFRunLoop!
  private var apps: [pid_t: App] = [:]
  private var tracker = WindowTracker()
  private var model = SpaceModel(names: Configuration.defaults.spaces.map(\.name))
  private var timer: CFRunLoopTimer?
  private var applier = FrameApplier()
  private var concealer = Concealer()
  /// The Space whose windows are on screen; every other Space's windows are concealed.
  /// ponytail: one shown Space across all displays; per-display Spaces come with the mapping.
  private var shown: SpaceID
  private var screens: [ScreenArea] = []
  /// The layout each Space shows, chosen from the menu for this session; Stack until chosen.
  private var layouts: [SpaceID: LayoutName] = [:]
  /// Sizing and viewport per Space and display, so two displays never share a strip or tree.
  private var layoutStates: [LayoutKey: SpaceLayoutState] = [:]
  /// Shown-Space windows the layout had no room for, hidden until they fit again.
  private var overflowed: Set<WindowID> = []
  /// The last pass placed windows by focus (Monocle, Scrolling, overflow), so a focus change
  /// needs another pass.
  private var followsFocus = false
  private let store = RecoveryStore()
  /// What the last session left that no live window has matched yet.
  private var recovery = Recovery()
  private var saved: RecoveryState?

  init(
    onChange: @escaping @Sendable (ObserverState) -> Void,
    onReport: @escaping @Sendable (String) -> Void
  ) {
    self.onChange = onChange
    self.onReport = onReport
    shown = model.focusedSpace
    let ready = DispatchSemaphore(value: 0)
    let thread = Thread { [unowned self] in
      runLoop = CFRunLoopGetCurrent()
      RunLoop.current.add(NSMachPort(), forMode: .default)
      ready.signal()
      RunLoop.current.run()
    }
    thread.name = "Ballast Accessibility"
    thread.qualityOfService = .userInitiated
    thread.start()
    ready.wait()
  }

  // MARK: Main-thread entry points

  func start(apps launched: [ObservedApp]) { perform { self.begin(launched) } }
  func stop() { perform { self.end() } }
  func appLaunched(_ app: ObservedApp) { perform { if self.timer != nil { self.observe(app) } } }
  func appTerminated(_ pid: pid_t) {
    perform {
      guard self.timer != nil, self.apps[pid] != nil else { return }
      self.forget(pid)
      self.apply(self.tracker.retainApps(Set(self.apps.keys)), reason: "app quit")
    }
  }
  func appChanged(_ pid: pid_t, _ event: String) {
    perform {
      guard self.timer != nil, let app = self.apps[pid] else { return }
      windowLog.info("\(app.info.name, privacy: .public): \(event, privacy: .public)")
      self.reconcile(app, alive: Self.aliveWindows())
      if event == "activated" { self.focus(app) }
    }
  }
  /// Screens as Accessibility sees them; the main thread sends them whenever they change.
  func setScreens(_ screens: [ScreenArea]) { perform { self.screens = screens } }
  /// Tiles the shown Space's windows with its layout on the screen each is on. Runs on the
  /// worker thread, so a slow app delays only the pass, never the menu.
  func tile() { perform { self.tilePass() } }
  /// Shows `space` in `layout` for this session (nothing is saved), tiling it when shown.
  func setLayout(_ layout: LayoutName, for space: SpaceID) {
    perform {
      self.layouts[space] = layout
      self.publish()
      if space == self.shown { self.tilePass() }
    }
  }
  /// Shows a Space, concealing every other Space's windows, all or nothing.
  func show(_ space: SpaceID) {
    perform { if self.timer != nil { self.switchSpace(to: space, raise: true) } }
  }
  /// Shows every window Ballast hid; picking a Space hides the others again.
  func showAll() { perform { if self.timer != nil { self.revealAll() } } }
  /// Shows every window Ballast hid, then stops observing. `done` runs afterwards on the
  /// worker thread, also when nothing was being observed.
  func pause(then done: @escaping @Sendable () -> Void) {
    perform {
      if self.timer != nil {
        self.revealAll()
        self.end()
      }
      done()
    }
  }
  /// Moves the focused window of app `pid` to another Space, concealing it if that Space is
  /// not shown.
  func send(focusedWindowOf pid: pid_t, to space: SpaceID) {
    perform { self.sendFocused(of: pid, to: space) }
  }

  private func perform(_ block: @escaping () -> Void) {
    CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
    CFRunLoopWakeUp(runLoop)
  }

  // MARK: Worker thread

  /// Starts observing. Space order, the shown Space and windows hidden by an earlier session
  /// (a crash, a pause, lost permission) come back from the recovery state before any new
  /// window is adopted.
  private func begin(_ launched: [ObservedApp]) {
    guard timer == nil else { return }
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.messagingTimeout)
    recovery = Recovery(store.load())
    saved = nil
    model = SpaceModel(names: Configuration.defaults.spaces.map(\.name))
    tracker = WindowTracker()
    applier = FrameApplier()
    concealer = Concealer()
    if let space = recovery.shown { model.focusSpace(space) }
    shown = model.focusedSpace
    timer = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + Self.reconcileInterval, Self.reconcileInterval, 0, 0
    ) { [unowned self] _ in reconcileAll() }
    CFRunLoopAddTimer(runLoop, timer, .defaultMode)
    for app in launched { observe(app) }
    recovery.prune(started: Self.processStart, alive: Self.aliveWindows())
    switchSpace(to: shown, raise: false)
    save()
    windowLog.info("observing \(self.apps.count) apps")
  }

  /// Stops observing. The recovery state is saved first, so the next Start, Resume or launch
  /// puts windows back into their Spaces instead of adopting them twice.
  private func end() {
    guard let timer else { return }
    save()
    CFRunLoopTimerInvalidate(timer)
    self.timer = nil
    for pid in Array(apps.keys) { forget(pid) }
    windowLog.info("observation suspended")
    publish()
  }

  private func observe(_ info: ObservedApp) {
    guard info.pid != ownPID, apps[info.pid] == nil else { return }
    var created: AXObserver?
    guard AXObserverCreate(info.pid, axCallback, &created) == .success, let observer = created
    else { return }
    let element = AXUIElementCreateApplication(info.pid)
    AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
    let app = App(info: info, element: element, observer: observer)
    apps[info.pid] = app
    for name in Self.appNotifications {
      AXObserverAddNotification(observer, element, name as CFString, refcon)
    }
    CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(observer), .defaultMode)
    reconcile(app, alive: Self.aliveWindows())
  }

  private func forget(_ pid: pid_t) {
    guard let app = apps.removeValue(forKey: pid) else { return }
    CFRunLoopRemoveSource(runLoop, AXObserverGetRunLoopSource(app.observer), .defaultMode)
  }

  private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

  fileprivate func handle(_ element: AXUIElement, _ notification: String) {
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, let app = apps[pid] else { return }
    switch notification {
    case kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
      kAXApplicationHiddenNotification, kAXApplicationShownNotification:
      windowLog.info("\(app.info.name, privacy: .public): \(notification, privacy: .public)")
      reconcile(app, alive: Self.aliveWindows())
    case kAXFocusedWindowChangedNotification:
      reconcile(app, alive: Self.aliveWindows())
      focus(app)
    case kAXMovedNotification, kAXResizedNotification:
      let fullscreen: Bool? = attribute(element, "AXFullScreen")
      guard let id = windowID(element, pid: app.info.pid),
        case .success(let frame) = Self.readFrame(element)
      else { return logWindow(app, element, notification) }
      // Own writes and parking are expected; only hand drags are worth noting. None starts a pass.
      if concealer.concealed[id] == nil, applier.note(id, frame: frame) == .user {
        logWindow(app, element, fullscreen == true ? "fullscreen" : "changed by user")
      }
    default:
      logWindow(app, element, notification)
    }
  }

  private func reconcileAll() {
    let alive = Self.aliveWindows()
    for app in apps.values { reconcile(app, alive: alive) }
    apply(tracker.retainApps(Set(apps.keys)), reason: "app gone")
    // Listed state changes (tab switches, other Spaces) without a delta; refresh the menu too.
    publish()
  }

  private func reconcile(_ app: App, alive: Set<WindowID>?) {
    let listed = manageableWindows(app)
    if let listed {
      for (id, element) in listed where app.windows[id] == nil {
        app.windows[id] = element
        for name in Self.windowNotifications {
          AXObserverAddNotification(app.observer, element, name as CFString, refcon)
        }
      }
    }
    let delta = tracker.reconcile(pid: app.info.pid, listed: listed?.map(\.0), alive: alive)
    for id in delta.removed {
      app.windows[id] = nil
      applier.forget(id)
      concealer.forget(id)
    }
    apply(delta, reason: app.info.name)
  }

  private func apply(_ delta: WindowDelta, reason: String) {
    guard !delta.isEmpty else { return }
    for id in delta.added {
      windowLog.info("\(reason, privacy: .public): opened \(id.number)")
      let key = key(id)
      if key.map({ !recovery.place(id, key: $0, in: &model) }) ?? true { model.adopt(id) }
      if let key, let record = recovery.takeRecord(for: key) { takeOver(id, record) }
    }
    for id in delta.removed {
      windowLog.info("\(reason, privacy: .public): closed \(id.number)")
      model.remove(id)
    }
    publish()
  }

  /// Takes over a window an earlier session hid. It stays hidden unless its Space is shown;
  /// a record that cannot be checked yet is kept.
  private func takeOver(_ id: WindowID, _ record: RecoveryRecord) {
    let client = AXFrameClient(apps: apps)
    switch concealer.adopt(record, screens: screens, client: client) {
    case .failure:
      recovery.keep(record)
      windowLog.info("kept recovery record for \(self.label(id), privacy: .public)")
    case .success(true) where model.spaceID(containing: id) == shown && isRevealable(id):
      _ = concealer.reveal(id, screens: screens, client: client)
    case .success:
      break
    }
  }

  private func tilePass() {
    // No screens (lid closed mid-change, displays settling): no target exists, write nothing.
    guard timer != nil, !screens.isEmpty, let space = model.space(shown) else { return }
    let client = AXFrameClient(apps: apps)
    let now = ProcessInfo.processInfo.systemUptime
    var report = FrameReport()
    let layout = layouts[space.id] ?? .stack
    overflowed = overflowed.filter { concealer.concealed[$0] != nil }
    let candidates = space.windows.filter { isPresent($0) && concealer.concealed[$0] == nil }
    var current = applier.read(candidates, now: now, client: client, report: &report)
      .filter { id, _ in isTileable(id) }
    // Windows the layout hid take part where they will come back to.
    for id in space.windows where overflowed.contains(id) && isConcealable(id) {
      current[id] = concealer.concealed[id]?.restore
    }
    var failures: [String] = []
    followsFocus = layout == .monocle || layout == .scrolling
    for (index, screen) in screens.enumerated() {
      let members = space.windows.filter {
        current[$0].flatMap { ScreenArea.index(of: $0, in: screens) } == index
      }
      guard !members.isEmpty else { continue }
      let input = LayoutInput(
        bounds: screen.visible, windows: members, floating: space.floating,
        minimums: applier.learnedMinimums, frames: current)
      let key = LayoutKey(space: space.id, screen: screen.id)
      var state = layoutStates[key] ?? SpaceLayoutState()
      state.select(layout)
      state.windowsChanged(input)
      var arrangement = state.arrange(input, focus: space.lastFocus)
      state.follow(input, focus: space.lastFocus)
      layoutStates[key] = state
      if !arrangement.overflow.isEmpty { followsFocus = true }
      // Focus always reaches a window: one the layout has no room for shows over the work area.
      if let focus = space.lastFocus, let i = arrangement.overflow.firstIndex(of: focus) {
        arrangement.overflow.remove(at: i)
        arrangement.floats.append(WindowFrame(focus, arrangement.workArea))
        arrangement.raised = focus
      }
      let placed = arrangement.tiles + arrangement.floats
      let hide = arrangement.overflow.filter { concealer.concealed[$0] == nil }
      guard savePending(hide) else {
        failures.append("could not save recovery state")
        continue
      }
      let switched = concealer.switchSpaces(
        conceal: hide, reveal: placed.map(\.window).filter(overflowed.contains),
        screens: screens, client: client)
      if let failure = switched.failure {
        failures.append(describe(failure))
        continue
      }
      overflowed.subtract(switched.revealed)
      overflowed.formUnion(switched.concealed)
      applier.apply(placed, current: current, now: now, client: client, report: &report)
      if let raised = arrangement.raised { raise(raised) }
    }
    let summary = ([report.summary] + failures).joined(separator: "; ")
    windowLog.info("tile pass (\(layout.rawValue, privacy: .public)): \(summary, privacy: .public)")
    onReport("Last pass: \(summary)")
    publish()
  }

  private struct LayoutKey: Hashable {
    let space: SpaceID
    let screen: UInt32
  }

  /// Conceals every other Space's windows and reveals `target`'s, all or nothing. The windows
  /// about to be hidden are saved first; with no saved record nothing is hidden. On failure
  /// the model goes back to the shown Space and the reason is reported.
  private func switchSpace(to target: SpaceID, raise: Bool) {
    guard let to = model.space(target), let from = model.space(shown) else { return }
    let outgoing = model.spaces.filter { $0.id != target }.flatMap(\.windows)
      .filter { concealer.concealed[$0] == nil && isConcealable($0) }
    let incoming = to.windows.filter { concealer.concealed[$0] != nil && isRevealable($0) }
    guard target != shown || !outgoing.isEmpty || !incoming.isEmpty else { return }
    guard !screens.isEmpty else {
      model.focusSpace(shown)
      return report("Stayed on \(from.name): no screens to place windows on")
    }
    guard savePending(outgoing) else {
      model.focusSpace(shown)
      return report("Stayed on \(from.name): could not save recovery state")
    }
    let result = concealer.switchSpaces(
      conceal: outgoing, reveal: incoming, screens: screens, client: AXFrameClient(apps: apps))
    if let failure = result.failure {
      model.focusSpace(shown)
      save()
      return report("Stayed on \(from.name): \(describe(failure))")
    }
    shown = target
    model.focusSpace(target)
    save()
    // The switch showed every window of `target`; a pass hides again what its layout has no
    // room for. A Stack Space without overflow keeps the frames it had.
    let hadOverflow = !overflowed.isDisjoint(with: result.revealed)
    overflowed.subtract(result.revealed)
    followsFocus = false
    if raise, let id = to.lastFocus { self.raise(id) }
    report("Showing \(to.name): \(result.concealed.count) hidden, \(result.revealed.count) shown")
    if hadOverflow || (layouts[target] ?? .stack) != .stack { tilePass() }
  }

  private func sendFocused(of pid: pid_t, to target: SpaceID) {
    guard timer != nil, let app = apps[pid],
      let element: AXUIElement = attribute(app.element, kAXFocusedWindowAttribute),
      let id = windowID(element, pid: pid), let from = model.spaceID(containing: id),
      from != target, let position = model.space(from)?.windows.firstIndex(of: id),
      let name = model.space(target)?.name, model.move(id, to: target)
    else { return }
    let outgoing = target != shown && isConcealable(id) ? [id] : []
    guard savePending(outgoing) else {
      model.move(id, to: from, at: position)
      return report("Kept \(label(id)) where it was: could not save recovery state")
    }
    let result = concealer.switchSpaces(
      conceal: outgoing, reveal: target == shown ? [id] : [], screens: screens,
      client: AXFrameClient(apps: apps))
    if let failure = result.failure {
      model.move(id, to: from, at: position)
      save()
      return report("Kept \(label(id)) where it was: \(describe(failure))")
    }
    save()
    report("Sent \(label(id)) to \(name)")
  }

  /// Reveals every window Ballast hid. One Ballast minimized in an app the user hid stays
  /// minimized, since showing it would unhide the app; its record is kept, as is the record
  /// of any window that did not verifiably come back.
  private func revealAll() {
    let client = AXFrameClient(apps: apps)
    var kept: [WindowID] = []
    for id in concealer.concealed.keys.sorted(by: { ($0.pid, $0.number) < ($1.pid, $1.number) }) {
      if !isRevealable(id) {
        kept.append(id)
      } else if case .failure = concealer.reveal(id, screens: screens, client: client) {
        kept.append(id)
      }
    }
    save()
    report(
      kept.isEmpty
        ? "Showing all windows"
        : "Showing all windows except " + kept.map(label).joined(separator: ", "))
  }

  /// Records the frames of windows about to be hidden before anything moves. Minimized
  /// windows are skipped: the concealer leaves them alone.
  private func savePending(_ windows: [WindowID]) -> Bool {
    guard !windows.isEmpty else { return true }
    let client = AXFrameClient(apps: apps)
    var pending: [WindowID: CGRect] = [:]
    for id in windows {
      guard case .success(false) = client.isMinimized(id),
        case .success(let frame) = client.frame(of: id)
      else { continue }
      pending[id] = frame
    }
    return save(pending: pending)
  }

  /// Writes the recovery state when it changed. False when it could not be written.
  @discardableResult
  private func save(pending: [WindowID: CGRect] = [:]) -> Bool {
    guard timer != nil else { return true }
    let state = RecoveryState(
      model: model, shown: shown, concealer: concealer, pending: pending,
      carried: recovery.leftover, key: key)
    guard state != saved else { return true }
    do {
      try store.save(state)
      saved = state
      return true
    } catch {
      windowLog.error("recovery state not saved: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  private func key(_ id: WindowID) -> WindowKey? {
    apps[id.pid]?.started.map { WindowKey(pid: id.pid, started: $0, number: id.number) }
  }

  /// When `pid`'s process started, or `nil` when there is no such process.
  static func processStart(_ pid: pid_t) -> Double? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else {
      return nil
    }
    let start = info.kp_proc.p_starttime
    return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
  }

  private func report(_ text: String) {
    windowLog.info("\(text, privacy: .public)")
    onReport(text)
    publish()
  }

  private func describe(_ failure: SwitchFailure) -> String {
    let reason =
      switch failure.error {
      case .frame(.unresponsive): "the app is not responding"
      case .frame(.rejected): "the window refused"
      case .noSafeSpot: "no position hides it on these displays and it would not minimize"
      case .notRestored: "it did not come back on screen"
      }
    var text =
      "could not \(failure.step == .conceal ? "hide" : "show") \(label(failure.window)), \(reason)"
    if !failure.stranded.isEmpty {
      text += "; not put back: " + failure.stranded.map(label).joined(separator: ", ")
    }
    return text
  }

  private func label(_ id: WindowID) -> String {
    "\(apps[id.pid]?.info.name ?? "pid \(id.pid)") #\(id.number)"
  }

  private func raise(_ id: WindowID) {
    guard let app = apps[id.pid], let element = app.windows[id] else { return }
    AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    AXUIElementSetAttributeValue(app.element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
  }

  /// Listed by its app, so Accessibility can reach it.
  private func isPresent(_ id: WindowID) -> Bool {
    tracker.listed.contains(id) && apps[id.pid]?.windows[id] != nil
  }

  /// Minimized and fullscreen windows and hidden apps keep their state.
  private func isTileable(_ id: WindowID) -> Bool {
    guard let app = apps[id.pid], let element = app.windows[id] else { return false }
    let minimized: Bool? = attribute(element, kAXMinimizedAttribute)
    return minimized != true && isConcealable(id)
  }

  /// Windows Ballast may hide: present, named across sessions so the hide can be recovered,
  /// not fullscreen (macOS gives those their own Space), app not hidden by the user.
  /// Minimized ones are passed on; the concealer leaves them alone.
  private func isConcealable(_ id: WindowID) -> Bool {
    guard isPresent(id), key(id) != nil, let app = apps[id.pid], let element = app.windows[id]
    else {
      return false
    }
    let hidden: Bool? = attribute(app.element, kAXHiddenAttribute)
    let fullscreen: Bool? = attribute(element, "AXFullScreen")
    return hidden != true && fullscreen != true
  }

  /// False for a window Ballast minimized in an app the user hid: unminimizing it would
  /// unhide the app.
  private func isRevealable(_ id: WindowID) -> Bool {
    guard concealer.concealed[id]?.method == .minimized, let app = apps[id.pid] else {
      return true
    }
    let hidden: Bool? = attribute(app.element, kAXHiddenAttribute)
    return hidden != true
  }

  static func readFrame(_ element: AXUIElement) -> Result<CGRect, FrameError> {
    var origin = CGPoint.zero
    var size = CGSize.zero
    let position = axValue(element, kAXPositionAttribute, .cgPoint, &origin)
    guard position == .success else { return .failure(FrameError(position)) }
    let extent = axValue(element, kAXSizeAttribute, .cgSize, &size)
    guard extent == .success else { return .failure(FrameError(extent)) }
    return .success(CGRect(origin: origin, size: size))
  }

  /// Records focus. Focus landing on a window of a hidden Space (Cmd-Tab, Dock, Mission
  /// Control) shows that Space.
  private func focus(_ app: App) {
    guard let window: AXUIElement = attribute(app.element, kAXFocusedWindowAttribute),
      let id = windowID(window, pid: app.info.pid)
    else { return }
    let before = model.space(shown)?.lastFocus
    guard model.focus(id) else { return }
    windowLog.info("\(app.info.name, privacy: .public): focused \(id.number)")
    if model.focusedSpace != shown {
      switchSpace(to: model.focusedSpace, raise: false)
    } else if followsFocus, before != id {
      tilePass()
    }
  }

  /// The app's manageable windows, or `nil` when it did not answer in time.
  private func manageableWindows(_ app: App) -> [(WindowID, AXUIElement)]? {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(app.element, kAXWindowsAttribute as CFString, &value)
    if result == .cannotComplete || result == .notImplemented { return nil }
    guard result == .success, let elements = value as? [AXUIElement] else { return [] }
    return elements.compactMap { element in
      guard let id = windowID(element, pid: app.info.pid) else { return nil }
      let candidate = WindowCandidate(
        id: id, role: attribute(element, kAXRoleAttribute),
        subrole: attribute(element, kAXSubroleAttribute))
      return WindowClassifier.isManageable(candidate, ownPID: ownPID) ? (id, element) : nil
    }
  }

  private func windowID(_ element: AXUIElement, pid: pid_t) -> WindowID? {
    var number: CGWindowID = 0
    guard axWindowNumber(element, &number) == .success, number != 0 else { return nil }
    return WindowID(pid: pid, number: Int(number))
  }

  private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
      return nil
    }
    return value as? T
  }

  private func logWindow(_ app: App, _ element: AXUIElement, _ event: String) {
    let number = windowID(element, pid: app.info.pid)?.number ?? 0
    windowLog.info("\(app.info.name, privacy: .public): \(event, privacy: .public) \(number)")
  }

  /// Every window the window server has, on any macOS Space, minimized or not; `nil` when the
  /// list could not be read. Needs no Screen Recording access: only numbers and owners are read.
  private static func aliveWindows() -> Set<WindowID>? {
    guard let info = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    return Set(
      info.compactMap { entry in
        guard let pid = entry[kCGWindowOwnerPID as String] as? Int32,
          let number = entry[kCGWindowNumber as String] as? Int
        else { return nil }
        return WindowID(pid: pid, number: number)
      })
  }

  private func publish() {
    save()
    let windows = model.spaces.flatMap(\.windows).map { id in
      WindowSummary(
        id: id, app: apps[id.pid]?.info.name ?? "pid \(id.pid)",
        listed: tracker.listed.contains(id), concealed: concealer.concealed[id] != nil)
    }
    let spaces = model.spaces.map {
      SpaceSummary(
        id: $0.id, name: $0.name, shown: $0.id == shown, layout: layouts[$0.id] ?? .stack)
    }
    onChange(ObserverState(windows: windows, spaces: spaces))
  }

  /// Frames through Accessibility. Position, then size, then position again when the size
  /// changed, so a move to another display is not clamped by the display it left. Only a
  /// timeout is an error: anything else the app refuses shows up in the readback.
  private struct AXFrameClient: ConcealClient {
    let apps: [pid_t: App]

    func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
      guard let element = apps[window.pid]?.windows[window] else { return .failure(.rejected) }
      var value: CFTypeRef?
      let result = AXUIElementCopyAttributeValue(
        element, kAXMinimizedAttribute as CFString, &value)
      guard result == .success else { return .failure(FrameError(result)) }
      return .success((value as? Bool) == true)
    }

    func setMinimized(_ minimized: Bool, of window: WindowID) -> Result<Void, FrameError> {
      guard let element = apps[window.pid]?.windows[window] else { return .failure(.rejected) }
      let flag = minimized ? kCFBooleanTrue! : kCFBooleanFalse!
      let result = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, flag)
      return result == .cannotComplete ? .failure(.unresponsive) : .success(())
    }

    func frame(of window: WindowID) -> Result<CGRect, FrameError> {
      guard let element = apps[window.pid]?.windows[window] else { return .failure(.rejected) }
      return WindowObserver.readFrame(element)
    }

    func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<
      Void, FrameError
    > {
      guard let app = apps[window.pid], let element = app.windows[window] else {
        return .failure(.rejected)
      }
      // Enhanced UI (set for assistive tech by Chrome and Electron apps) animates and
      // reverts programmatic frames; switch it off for the write only.
      let enhancedUI = "AXEnhancedUserInterface" as CFString
      var enhanced: CFTypeRef?
      let wasEnhanced =
        AXUIElementCopyAttributeValue(app.element, enhancedUI, &enhanced) == .success
        && (enhanced as? Bool) == true
      if wasEnhanced { AXUIElementSetAttributeValue(app.element, enhancedUI, kCFBooleanFalse) }
      defer {
        if wasEnhanced { AXUIElementSetAttributeValue(app.element, enhancedUI, kCFBooleanTrue) }
      }
      var origin = target.origin
      var size = target.size
      let position = AXValueCreate(.cgPoint, &origin)!
      let resize = size != current.size
      var steps: [(String, AXValue)] = []
      if origin != current.origin || resize { steps.append((kAXPositionAttribute, position)) }
      if resize {
        steps.append((kAXSizeAttribute, AXValueCreate(.cgSize, &size)!))
        steps.append((kAXPositionAttribute, position))
      }
      for (name, value) in steps {
        if AXUIElementSetAttributeValue(element, name as CFString, value) == .cannotComplete {
          return .failure(.unresponsive)
        }
      }
      return .success(())
    }
  }
}

extension FrameError {
  init(_ error: AXError) { self = error == .cannotComplete ? .unresponsive : .rejected }
}

private func axValue(
  _ element: AXUIElement, _ name: String, _ type: AXValueType, _ out: UnsafeMutableRawPointer
) -> AXError {
  var value: CFTypeRef?
  let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
  guard result == .success else { return result }
  guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
    AXValueGetValue(value as! AXValue, type, out)
  else { return .failure }
  return .success
}

private func axCallback(
  _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
  _ refcon: UnsafeMutableRawPointer?
) {
  guard let refcon else { return }
  Unmanaged<WindowObserver>.fromOpaque(refcon).takeUnretainedValue()
    .handle(element, notification as String)
}
