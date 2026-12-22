import AppKit
import ApplicationServices
import BallastCore
import Synchronization
import os

private typealias GetWindow =
  @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

/// `_AXUIElementGetWindow`: private, so looked up at launch (nil when gone) rather than linked,
/// which would stop Ballast from launching on a macOS without it.
private let systemIdentity = WindowIdentity<AXUIElement>(
  dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map { symbol in
    let get = unsafeBitCast(symbol, to: GetWindow.self)
    return { element, number in get(element, &number) }
  })

let windowLog = Logger(subsystem: AppIdentity.bundleIdentifier, category: "windows")

enum ReportAudience {
  case log, user

  func space(_ space: Space?) -> String {
    guard let space else { return "" }
    return self == .log ? space.id.description : space.name
  }

  func window(_ id: WindowID, app: String? = nil) -> String {
    let owner = self == .user ? app : nil
    return "\(owner ?? "pid \(id.pid)") #\(id.number)"
  }
}

/// A regular app and the process that owns its windows.
private struct ObservedApp {
  /// Nil only for an app inspected for an emergency restore that LaunchServices does not know.
  let running: NSRunningApplication?
  let pid: pid_t
  let name: String
  let bundleID: String?
}

struct RuleWindow: Identifiable, Sendable {
  let id: WindowID
  let title: String
  let nickname: String?
  let identifier: String?
}

/// A single snapshot for the menu, bars and Overview.
struct ObserverState: Sendable, Equatable {
  var windows: [WindowSummary] = []
  var spaces: [SpaceSummary] = []
  var placement: DisplayPlacement?
  var moves: [DisplayMove] = []
  var working = WorkingLayouts()
  /// Only a live picker or pair has UI. Recovery may continue after it disappears.
  var comparison: CompareSession?
  var comparisonRefusals: [WindowID: CompareRefusal] = [:]
  /// App trouble the menu and the diagnostic report share.
  var trouble = TroubleState()
}

/// Owns every Accessibility call on a dedicated thread with its own run loop, so an unresponsive
/// app can delay only this thread (bounded by the messaging timeout), never the menu.
/// All mutable state is touched only on that thread.
final class WindowObserver: WindowTracking, @unchecked Sendable {
  private static let messagingTimeout: Float = 1
  /// Quiet time after the last display, sleep or wake event before a placement pass.
  private static let settleDelay: CFTimeInterval = 1
  /// Gathers a minimize or restore and its repeats into one reflow.
  private static let reflowDelay: CFTimeInterval = 0.05
  private static let windowNotifications = [
    kAXUIElementDestroyedNotification, kAXMovedNotification, kAXResizedNotification,
    kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    kAXTitleChangedNotification,
  ]

  private final class App {
    let info: ObservedApp
    let element: AXUIElement
    let observer: AXObserver
    /// When the process started; names its windows across Ballast sessions.
    let started: Double
    var notifications = AppNotifications()
    var windows: [WindowID: AXUIElement] = [:]
    var discovery = WindowDiscovery<AXUIElement>()
    var discoveryRetryPending = false
    var routes: NativeTabRouting<AXUIElement>
    var pendingTargets: Set<WindowID> = []
    var excluded: Set<WindowID> = []
    var complete = false

    init(info: ObservedApp, started: Double, element: AXUIElement, observer: AXObserver) {
      self.info = info
      self.element = element
      self.observer = observer
      self.started = started
      routes = NativeTabRouting(pid: info.pid)
    }
  }

  private enum PollOwner {
    case observed(App)
    case launch(NSRunningApplication)
  }

  private let onChange: @Sendable (ObserverState) -> Void
  private var updates = ObserverUpdates<ObserverState, AXUIElement>()
  private var summaries = ObserverSummaries()
  /// The last tile pass or Space switch, in words; a failed switch says why.
  private let onReport: @Sendable (String) -> Void
  private let onCommandRefusal: @Sendable (String) -> Void
  private let onOutline: @Sendable (WindowFrame?, DropPreview?) -> Void
  private let onRaise: @Sendable (WindowID) -> Void
  private var dock: (app: NSRunningApplication, observer: AXObserver)?
  private var desktopOutline = DesktopOutline()
  private var outline: WindowFrame?
  private var preview: DropPreview?
  private let ownPID = ProcessInfo.processInfo.processIdentifier
  private var runLoop: CFRunLoop!
  private var sweep: ObservationSweep!
  private var apps: [pid_t: App] = [:]
  private var awaitingOwner: Set<NSRunningApplication> = []
  /// Membership, focus, shown Spaces, hides and overflow: the one value every Space switch,
  /// focus-driven switch and send commits or rolls back. The accessors below reach into it.
  private var session = SpaceSession(model: SpaceModel(configuration: .defaults))
  private var pickerCache = ComparePickerCache()
  private var pickerCooling: [Int32] = []
  private var model: SpaceModel {
    get { session.model }
    _modify { yield &session.model }
  }
  private var concealer: Concealer {
    get { session.concealer }
    _modify { yield &session.concealer }
  }
  /// The arrangement for the current displays and the Space each display shows; every other
  /// Space's windows are concealed.
  private var setup: SetupTracker {
    get { session.setup }
    _modify { yield &session.setup }
  }
  /// Shown-Space windows the layout had no room for, hidden until they fit again.
  private var overflowed: Set<WindowID> { session.overflowed }
  private var timer: CFRunLoopTimer?
  /// No timers or incoming AX events while paused. Keep the tracker, observers and session
  /// together so the first fresh listing can distinguish survivors from new arrivals.
  private var paused = false
  private var applier = FrameApplier()
  /// Every Accessibility request goes through it: one timeout leaves that owner alone for a
  /// cooldown, so other apps keep working.
  private let gate = OwnerGate(
    clock: { ProcessInfo.processInfo.systemUptime }, started: WindowObserver.processStart)
  private var motionTimer: CFRunLoopTimer?
  private var motionTrace: InteractionTrace?
  fileprivate var trackingDrag: Bool { drag != nil }
  private var motionEpoch: UInt64 = 0
  private var reduceMotion = false
  private let slides: SlideOverlay
  /// The configuration's Spaces (followed by ID) and saved setups (read every pass).
  private var config = Configuration.defaults
  /// The latest display snapshot and screens from the main thread, always sent together.
  private var displays: [DisplayDescriptor] = []
  private var screens: [ScreenArea] = []
  /// Armed by each display, sleep or wake event; the placement pass runs when it fires.
  private var settleTimer: CFRunLoopTimer?
  private var asleep = false
  private var placementChange = PlacementChange()
  /// Overview needs keyboard focus even when the focused Space has no active row.
  private let keyboardFocus = Mutex<WindowID?>(nil)
  var lastFocusedWindow: WindowID? { keyboardFocus.withLock { $0 } }
  /// Main issues a generation immediately; only the worker installs its snapshot.
  private let epoch = DisplayEpoch()
  private var actionAge = ActionAgeGate()
  /// Only admitted commands change temporary layouts. Main reads them in the snapshot.
  private var working = WorkingLayouts()
  /// Where the last pass placed each shown Space's windows, for choosing neighbours.
  private var placedFrames: [SpaceID: [WindowFrame]] {
    get { session.placedFrames }
    _modify { yield &session.placedFrames }
  }
  private var reflowTimer: CFRunLoopTimer?
  /// Sizing and viewport per Space and screen role, independent of display handles.
  private var layoutStates: [LayoutKey: SpaceLayoutState] {
    get { session.layoutStates }
    _modify { yield &session.layoutStates }
  }
  private let store = RecoveryStore()
  /// What the last session left that no live window has matched yet.
  private var recovery = Recovery()
  private var checkpoint = RecoveryCheckpoint()
  private var savedKeys: [WindowID: WindowKey] = [:]
  private let sessionStore: SessionStore
  private lazy var restart = SessionDiscovery(store: sessionStore)
  private var batchingDiscovery = false
  private var needsPlacement = false
  /// Game windows Ballast must not touch. Kept after stop so an early set survives `start`.
  private var immersive: Set<WindowID> = []
  private var immersiveFrames: [WindowID: CGRect] = [:]
  /// Main records the original press before the first changed frame reaches the AX thread.
  private let mouseDown = Mutex<CGPoint?>(nil)
  /// One pointer, one source. The live preview never mutates the layout or Space order.
  private let dragActions = Mutex(DragActionGate())
  private var drag: WindowDrag? {
    didSet {
      if drag?.window != oldValue?.window { dragActions.withLock { $0.window = drag?.window } }
    }
  }
  private var dragResize: ResizeTarget?
  private var dragDisplays: [(SpaceID, CGRect)] = []
  private var dragTarget: DropTarget?
  /// The display epoch when the current drags began; a drag across a display change is dropped.
  private var dragEpoch: UInt64 = 0
  private var dragTimer: CFRunLoopTimer?
  private var dragSampler = DragSampler()
  /// The attached window whose hand move is waiting for the mouse button to come up.
  private var attachedWatch: WindowID?
  private let spaceBar: SpaceBarTargets

  init(
    slides: SlideOverlay, sessionStore: SessionStore, spaceBar: SpaceBarTargets,
    onChange: @escaping @Sendable (ObserverState) -> Void,
    onReport: @escaping @Sendable (String) -> Void,
    onCommandRefusal: @escaping @Sendable (String) -> Void,
    onOutline: @escaping @Sendable (WindowFrame?, DropPreview?) -> Void,
    onRaise: @escaping @Sendable (WindowID) -> Void
  ) {
    self.slides = slides
    self.sessionStore = sessionStore
    self.spaceBar = spaceBar
    self.onChange = onChange
    self.onReport = onReport
    self.onCommandRefusal = onCommandRefusal
    self.onOutline = onOutline
    self.onRaise = onRaise
    let ready = DispatchSemaphore(value: 0)
    let thread = Thread { [unowned self] in
      AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.messagingTimeout)
      runLoop = CFRunLoopGetCurrent()
      sweep = ObservationSweep(loop: runLoop)
      RunLoop.current.add(NSMachPort(), forMode: .default)
      let delivery = ObservationLoop.onTurnEnd { [unowned self] in
        resolveFocus()
        updates.flush(
          snapshot: snapshot, onChange: self.onChange, refreshFocus: { refreshOutline() })
      }
      CFRunLoopAddObserver(runLoop, delivery, .defaultMode)
      ready.signal()
      RunLoop.current.run()
    }
    thread.name = "Ballast Accessibility"
    thread.qualityOfService = .userInitiated
    thread.start()
    ready.wait()
  }

  // MARK: Main-thread entry points

  func setMouseDown(_ point: CGPoint?) {
    mouseDown.withLock { $0 = point }
  }

  /// Selecting a game is the only command allowed to raise its actual render window.
  /// Games may not expose a standard AX window, so also check the owner's raw listing.
  func activateGame(_ id: WindowID, app: NSRunningApplication) {
    perform {
      guard self.timer != nil, self.immersive.contains(id), !app.isTerminated else { return }
      let application = self.apps[id.pid]?.element ?? AXUIElementCreateApplication(id.pid)
      let element =
        self.apps[id.pid]?.windows[id]
        ?? {
          let windows: [AXUIElement]? = self.attribute(application, kAXWindowsAttribute)
          return windows?.first { self.windowID($0, pid: id.pid) == id }
        }()
      guard let element, self.windowID(element, pid: id.pid) == id, !app.isTerminated else {
        return
      }
      if self.attribute(element, kAXMinimizedAttribute) as Bool? == true {
        self.gate.send(id.pid, category: .action) {
          AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
      }
      guard !app.isHidden else { return }
      _ = self.raise(host: id, element: element, application: application, confirming: nil)
    }
  }

  /// Shields these windows (actual CG ids) from tiling, parking, focus, drags, ring and frame
  /// writes. They stay Space members, so leaving restores their slot. Safe before `start`.
  func setImmersiveWindows(_ windows: Set<WindowID>) {
    let generation = epoch.issue()
    perform {
      self.epoch.apply(generation)
      let changed = self.immersive.symmetricDifference(windows)
      guard !changed.isEmpty else { return }
      for id in windows.subtracting(self.immersive) {
        if let space = self.model.spaceID(containing: id) {
          self.immersiveFrames[id] = self.placedFrames[space]?.first { $0.window == id }?.frame
        }
      }
      self.immersive = windows
      guard self.timer != nil else { return }
      for id in changed { self.applier.cancelMotion(id) }
      if let dragged = self.drag?.window, changed.contains(dragged) { self.clearDrag() }
      self.refreshOutline()
      guard !self.settling, self.plan() != nil else {
        return self.publish()
      }
      self.applyPlacement()
      self.publish()
    }
  }

  /// The window itself, its tab host, or any window of an app with an app-wide immersive rule.
  private func isImmersive(_ id: WindowID) -> Bool {
    if immersive.contains(id) { return true }
    guard let app = apps[id.pid] else { return false }
    if let host = app.routes.recoveryTarget(of: id), immersive.contains(host) { return true }
    return config.rule(for: app.info.bundleID)?.policy == .immersive
      && app.info.running?.isActive == true && app.routes.name(of: id) != nil
  }

  /// Starts observing. `refused` gets why, on the worker thread, when the recovery state
  /// cannot be read; nothing is observed or written then.
  func start(
    apps launched: [NSRunningApplication], refused: @escaping @Sendable (String) -> Void
  ) {
    let generation = epoch.issued
    perform { self.begin(launched, generation: generation, refused: refused) }
  }
  func stop() {
    let generation = epoch.issue()
    perform {
      self.end()
      self.epoch.apply(generation)
    }
  }

  /// Unlike a manual pause, leave parked windows where they are.
  func suspendForFullScreen() {
    let generation = epoch.issue()
    perform {
      defer { self.epoch.apply(generation) }
      guard self.timer != nil else { return }
      self.paused = true
      self.suspend()
    }
  }

  func pause(
    screens: [ScreenArea], leaving: Bool = false, then done: @escaping @Sendable ([String]) -> Void
  ) {
    perform {
      guard self.timer != nil || self.paused else { return done([]) }
      self.screens = screens
      self.prepareForRestore()
      self.interruptComparison()
      self.paused = true
      self.suspend()
      done(self.restorePaused(leaving: leaving))
    }
  }

  func resume(apps: [NSRunningApplication], displays: [DisplayDescriptor], screens: [ScreenArea]) {
    let generation = epoch.issued
    perform {
      guard self.paused else { return }
      self.displays = displays
      self.screens = screens
      self.epoch.apply(generation)
      self.resumeSession(apps)
    }
  }

  /// Retry shown Spaces without resetting layout overrides or changing focus.
  func retryRestore() {
    perform {
      guard self.allowsAction(), self.timer != nil, !self.settling, self.plan() != nil else {
        return
      }
      if case .returning = self.session.comparison.phase {
        if self.session.endComparison(.interrupted, desktop: self.desktop()) {
          self.applyPlacement()
        }
        return self.publish()
      }
      _ = self.retryRecovery(force: true)
      self.applyPlacement()
    }
  }

  /// Count ignored windows as competitors, never as candidates. A second process of the
  /// same app needs a fresh listing in the same sweep, not yesterday's cached answer.
  private func sessionEvidence(
    fullSweep: Bool, model: SpaceModel, bundles: Set<String>?
  ) -> SessionDiscovery.Batch? {
    guard let token = sessionStore.generation else { return nil }
    var incomplete = Set(awaitingOwner.compactMap(\.bundleIdentifier))
    var seen: Set<String> = []
    var excluded: Set<WindowID> = []
    var listed: Set<WindowID> = []
    for app in apps.values {
      guard let bundle = app.info.bundleID else { continue }
      if !app.complete || (!fullSweep && !seen.insert(bundle).inserted) {
        incomplete.insert(bundle)
      }
      excluded.formUnion(app.excluded)
      listed.formUnion(app.routes.listed)
    }
    for space in model.spaces { excluded.formUnion(space.attached) }
    guard
      let hosts = SessionEvidence.collect(
        enabled: sessionStore.generation == token, listed: listed,
        loadKey: sessionStore.evidenceKey, bundles: bundles,
        bundleID: { self.apps[$0]?.info.bundleID }, windowKey: key,
        read: { id, name in
          guard self.sessionStore.generation == token, let element = self.apps[id.pid]?.windows[id]
          else { return nil }
          return self.attribute(element, name)
        }), sessionStore.generation == token
    else { return nil }
    // AX evidence belongs to the selected host; placement belongs to its logical tile.
    var identities: [WindowKey: SessionMatcher.Identity] = [:]
    for (host, identity) in hosts {
      guard let tile = apps[host.pid]?.routes.tile(for: host.id) else { return nil }
      identities[WindowKey(pid: tile.pid, started: host.started, number: tile.number)] = identity
    }
    var complete = Set(identities.values.map(\.app))
    // A tracked return can still hold a rank while missing from this listing.
    for app in apps.values {
      guard let bundle = app.info.bundleID,
        config.appRules.contains(where: { $0.bundleID == bundle && $0.policy == .ignore })
      else { continue }
      let needsIdentifier = config.appRules.contains {
        $0.bundleID == bundle && $0.match?.field == .identifier
      }
      for id in model.spaces.lazy.flatMap(\.windows)
      where id.pid == app.info.pid && !excluded.contains(id) {
        let element = app.routes.recoveryTarget(of: id).flatMap { app.windows[$0] }
        let identifier: String? =
          needsIdentifier ? element.flatMap { attribute($0, kAXIdentifierAttribute) } : nil
        if config.attaches(bundle, title: app.routes.title(of: id), identifier: identifier) {
          excluded.insert(id)
        }
      }
    }
    for (key, identity) in identities {
      guard let app = apps[key.pid], let bundle = app.info.bundleID else { continue }
      if incomplete.contains(bundle) || !gate.isAvailable(key.pid) {
        complete.remove(identity.app)
      }
    }
    return .init(identities: identities, completeApps: complete, ignored: excluded)
  }

  /// Include ignored windows and known windows temporarily missing from the AX list.
  func ruleWindows(for bundleID: String) async -> [RuleWindow] {
    await withCheckedContinuation { continuation in
      perform {
        var results: [RuleWindow] = []
        for app in self.apps.values where app.info.bundleID == bundleID {
          var windows = Dictionary(self.standardWindows(app) ?? [], uniquingKeysWith: { a, _ in a })
          for space in self.model.spaces {
            for id in space.windows where id.pid == app.info.pid {
              if let host = app.routes.recoveryTarget(of: id), windows[host] == nil {
                windows[host] = app.windows[host]
              }
            }
          }
          for (id, element) in windows {
            let tile = app.routes.tile(for: id)
            let fallback = tile.map(app.routes.title(of:)) ?? ""
            results.append(
              RuleWindow(
                id: id, title: self.attribute(element, kAXTitleAttribute) ?? fallback,
                nickname: tile.flatMap { app.routes.name(of: $0)?.nickname },
                identifier: self.attribute(element, kAXIdentifierAttribute)))
          }
        }
        continuation.resume(returning: results.sorted { $0.id.number < $1.id.number })
      }
    }
  }

  func rename(_ name: WindowName, to input: String?) {
    let trace = InteractionTrace.enqueue()
    perform {
      InteractionTrace.execute(trace) {
        guard let input else {
          trace?.finish(.cancelled)
          return
        }
        guard self.timer != nil, self.allowsAction(),
          self.name(of: name.window)?.canRename(from: name) == true
        else {
          trace?.finish(.dropped)
          return
        }
        _ = self.apps[name.window.pid]?.routes.rename(name, to: input)
        self.restart.edited(name.window)
        self.publish()
      }
    }
  }

  func setReduceMotion(_ reduce: Bool) {
    perform {
      self.reduceMotion = reduce
      if reduce {
        self.cancelSlide()
        self.advanceMotion(finish: true)
      }
    }
  }
  func appLaunched(_ app: NSRunningApplication) {
    perform {
      if self.timer != nil, app.activationPolicy == .regular {
        self.observe(app, alive: Self.aliveWindows())
      }
    }
  }
  func appTerminated(_ running: NSRunningApplication) {
    perform {
      self.awaitingOwner.remove(running)
      guard self.timer != nil, let pid = self.observedPID(running) else { return }
      self.terminated(pid)
    }
  }
  /// Every activation moves the outline, also to an app Ballast does not observe (none then).
  func appChanged(_ running: NSRunningApplication, _ event: String) {
    perform {
      guard self.timer != nil else { return }
      InteractionTrace.interval(event == "activated" ? .focus : .notification) {
        let pid = self.observedPID(running)
        if event == "activated" {
          self.updates.requestFocus(from: pid ?? running.processIdentifier)
          return
        }
        if let pid, let app = self.apps[pid] {
          windowLog.info("pid \(pid): \(event, privacy: .public)")
          self.reconcile(app, alive: Self.aliveWindows())
          if event == "hidden" || event == "unhidden" { self.appVisibilityChanged(app) }
        }
        self.refreshOutline()
      }
    }
  }

  typealias ConfigurationUpdate = (
    config: Configuration, saving: WorkingLayouts.LayoutSave?, destinations: [SpaceID: SpaceID]
  )

  func setConfiguration(_ update: ConfigurationUpdate) {
    perform { self.install(update) }
  }

  /// Check and install in one worker turn. Main never waits for AX, and no window can be
  /// adopted into a removed Space between the occupancy check and reconciliation.
  func changeConfiguration(
    _ change: @escaping @MainActor @Sendable (Configuration, Set<SpaceID>) -> ConfigurationUpdate?
  ) {
    perform {
      let current = self.config
      let occupied = self.recovery.leftover.occupiedSpaces(in: self.model)
      if let update = DispatchQueue.main.sync(execute: { change(current, occupied) }) {
        self.install(update)
      }
    }
  }

  /// Takes a new configuration. Running, the Spaces follow it by ID at once (a removed Space's
  /// windows go to `destinations`, unmatched recovery windows too, in Space order) and the
  /// desktop changes only where the arrangement does, raising nothing. Stopped, it takes
  /// effect when permission returns; the save already moved removed Spaces' saved windows.
  private func install(_ update: ConfigurationUpdate) {
    let (config, layout, destinations) = update
    let layoutsChanged = config.layouts != self.config.layouts
    let geometryChanged = layoutsChanged || config.changesWorkArea(from: self.config)
    if geometryChanged {
      dragResize = nil
      pickerCache.invalidate()
    }
    if layoutsChanged {
      for key in layoutStates.keys {
        layoutStates[key]?.applyPreferences(config.layouts, replacing: self.config.layouts)
      }
    }
    working.reconcile(from: self.config, to: config, saving: layout)
    self.config = config
    restart.changed()
    guard timer != nil || paused else { return }
    session.reconcile(with: config, destinations: destinations, recovery: &recovery, key: key)
    if paused || settling {
      setup.forgetRemovedSpaces(in: model.spaceOrder)
    }
    if paused {
      save()
      return
    }
    applyConfiguration(geometryChanged: geometryChanged)
  }

  /// Displays or screens changed (docking, a lid, a resolution). Bursts are coalesced into
  /// one placement pass once they stop.
  func displaysChanged(_ displays: [DisplayDescriptor], screens: [ScreenArea]) {
    let generation = epoch.issue()
    perform {
      self.cancelSlide()
      self.stopMotion()
      self.restart.changed()
      self.displays = displays
      self.screens = screens
      self.epoch.apply(generation)
      self.interruptComparison()
      if self.timer != nil { self.settle() }
      self.refreshOutline()
    }
  }
  /// The Mac or its displays are going to sleep: nothing is written until they wake.
  func willSleep() {
    let generation = epoch.issue()
    perform {
      defer { self.epoch.apply(generation) }
      guard self.timer != nil else { return }
      self.cancelSlide()
      self.interruptComparison()
      self.stopMotion()
      self.placementChange.noteFocus(self.focusedWindow())
      self.asleep = true
      self.refreshOutline()
    }
  }
  /// Woke with these displays: one placement pass once they settle. Focus is judged against
  /// the window focused before sleep.
  func didWake(_ displays: [DisplayDescriptor], screens: [ScreenArea]) {
    let generation = epoch.issue()
    perform {
      self.stopMotion()
      self.restart.changed()
      self.displays = displays
      self.screens = screens
      self.asleep = false
      self.epoch.apply(generation)
      self.interruptComparison()
      if self.timer != nil { self.settle() }
      self.refreshOutline()
    }
  }
  func syncWorking(setup: DisplaySetup) {
    perform {
      self.working.sync(setup: setup)
      if self.timer != nil { self.publish() }
    }
  }

  func changeLayout(
    of space: SpaceID, _ change: @escaping @Sendable (inout WorkingLayouts) -> Void
  ) {
    command {
      guard self.timer != nil, self.allowsAction() else {
        InteractionTrace.current?.finish(.dropped)
        return
      }
      let previous = self.layout(of: space)
      change(&self.working)
      if previous != self.layout(of: space) {
        for window in self.model.space(space)?.windows ?? [] {
          self.applier.resetMinimum(for: window)
        }
      }
      if space == self.dragResize?.space { self.dragResize = nil }
      self.publish()
      if self.isShown(space) { self.tilePass() }
    }
  }

  /// Save the choices at this point in the queue, even before the next publication.
  func readLayouts(_ save: @escaping @MainActor @Sendable (WorkingLayouts, [DisplayMove]) -> Void) {
    command {
      guard self.timer != nil, self.allowsAction() else {
        InteractionTrace.current?.finish(.dropped)
        return
      }
      InteractionTrace.decideOnMain { [working = self.working, moves = self.setup.moves] in
        save(working, moves)
      }
    }
  }

  func miniature(_ placement: BarPlacement) async -> SpaceMiniature? {
    let start = epoch.issued
    return await withCheckedContinuation { continuation in
      perform {
        let to = placement.space.id
        guard self.timer != nil, !self.settling, !self.stale(since: start),
          self.isShown(placement.window.space), placement.matches(self.model),
          self.layout(of: to) == placement.space.layout,
          self.setup.current?.display(of: to) == placement.space.screen,
          self.name(of: placement.window.id) == placement.window.name
        else { return continuation.resume(returning: nil) }
        let miniature = self.session.miniature(
          dragging: placement.window.id, to: to, desktop: self.desktop(), config: self.config,
          working: self.working, minimums: self.applier.learnedMinimums)
        continuation.resume(returning: self.stale(since: start) ? nil : miniature)
      }
    }
  }

  var actionGate: DragActionGate { dragActions.withLock { $0 } }

  /// Recheck on the worker in case a drag began after the controller accepted the command.
  private func allowsAction(dragging: WindowID? = nil, heldSince: UInt64? = nil) -> Bool {
    actionGate.allows(dragging: dragging, heldSince: heldSince, report: onCommandRefusal)
  }

  /// Stamp user commands, not background synchronization or in-progress drag callbacks.
  private func command(dropped: @escaping () -> Void = {}, _ body: @escaping () -> Void) {
    let queuedAt = ContinuousClock.now
    let trace = InteractionTrace.enqueue()
    perform {
      self.resolveFocus()
      InteractionTrace.execute(trace) {
        self.actionAge.run(queuedAt: queuedAt, report: self.reportDelay, dropped: dropped, body)
      }
    }
  }

  private func reportDelay(_ message: String) {
    windowLog.info("\(message, privacy: .public)")
    onCommandRefusal(message)
  }

  func requestTilingToggle(_ toggle: @escaping @MainActor @Sendable () -> Void) {
    command { InteractionTrace.decideOnMain(toggle) }
  }

  /// Menus, bars and keys share this queue. A changed resize returns its target for the
  /// next repeat; nil ends the chain, including when the command was dropped.
  func run(
    _ action: WindowAction, resize: ResizeTarget? = nil, heldSince: UInt64? = nil,
    done: (@MainActor @Sendable (ResizeTarget?) -> Void)? = nil
  ) {
    let start = epoch.issued
    func finish(_ resized: ResizeTarget?) {
      if let done { DispatchQueue.main.async { done(resized) } }
    }
    func dropped() {
      InteractionTrace.current?.finish(.dropped)
      finish(nil)
    }
    command(dropped: dropped) {
      guard self.timer != nil else { return dropped() }
      if case .resize = action, self.stale(since: start) { return dropped() }
      finish(self.act(action, resize: resize, heldSince: heldSince))
    }
  }

  func preserve(_ axes: WindowAnchor.Axes, for name: WindowName, focused: Bool) {
    let start = epoch.issued
    command {
      let id = name.window
      guard self.timer != nil, !self.settling, self.allowsAction(),
        let space = self.model.memberSpaceID(containing: id), self.isShown(space),
        self.name(of: id) == name, self.isLiveWindow(id),
        !focused || (self.model.focusTarget == id && self.focusedWindow() == id)
      else {
        InteractionTrace.current?.finish(.dropped)
        return
      }
      if !axes.isSubset(of: self.session.anchors[id]?.axes ?? []) {
        guard self.isConcealable(id), self.axClient.isMinimized(id) == .success(false) else {
          InteractionTrace.current?.finish(.refused)
          return
        }
      }
      guard !self.stale(since: start) else {
        InteractionTrace.current?.finish(.dropped)
        return
      }
      do {
        let changed = try Self.commitAnchor(
          axes, for: name, session: &self.session, tracker: self, restart: self.restart,
          save: { $0.save(to: self.desktop()) })
        if changed { self.tilePass(raising: false, only: [space]) }
      } catch {
        InteractionTrace.current?.finish(.refused)
        self.report("Could not save the window’s anchor")
      }
    }
  }

  static func commitAnchor(
    _ axes: WindowAnchor.Axes, for name: WindowName, session: inout SpaceSession,
    tracker: some WindowTracking, restart: SessionDiscovery, save: (SpaceSession) -> Bool
  ) throws(TransitionRefusal) -> Bool {
    var next = session
    guard next.updateAnchor(of: name, preserving: axes, tracker: tracker) else {
      return false
    }
    guard save(next) else { throw .notSaved(stranded: []) }
    session = next
    restart.edited(name.window)
    return true
  }

  func compare(
    _ request: CompareRequest, beforeToggle: (@MainActor @Sendable () -> Void)? = nil
  ) {
    let start = epoch.issued
    let apply = {
      guard !self.stale(since: start), request.isCurrent(in: self.session.comparison),
        self.allowsAction()
      else {
        InteractionTrace.current?.finish(.dropped)
        return
      }
      if let beforeToggle { DispatchQueue.main.sync { beforeToggle() } }
      do throws(CompareRefusal) {
        try self.applyComparison(request)
        // A publication can be unrelated, merged or unchanged. Acknowledge this write directly.
        if case .resize(_, _, let done?) = request,
          case .active(_, _, let split) = self.session.comparison.phase
        {
          DispatchQueue.main.async { done(split) }
        }
      } catch {
        InteractionTrace.current?.finish(.refused)
        self.onReport("Compare: \(error.message(label: self.displayLabel))")
      }
    }
    if case .toggle = request {
      command(apply)
    } else {
      perform(apply)
    }
  }

  func select(_ selection: OverviewSelection) {
    let start = epoch.issued
    perform {
      guard self.timer != nil, self.allowsAction() else { return }
      var desk = self.desktop()
      let previous = self.session.comparison
      desk.start = start
      let placement = desk
      defer { self.finishComparison(previous, desktop: placement, syncFocus: false) }
      desk.selection = selection
      if self.session.comparison.id != nil, !self.settling, desk.isCurrent() {
        if self.session.isComparing(selection.id) {
          _ = desk.activate(selection.id)
          return
        }
        self.session.endComparison(.activated(selection.id), desktop: placement)
        self.publish()
      }
      // Preparation reads the last committed layout while the proposed model holds the choice.
      var next = self.session
      var frames = FrameReport()
      let result = selection.commit(
        to: &next, desktop: desk, settling: self.settling, current: { desk.isCurrent() },
        prepare: { space, screen in
          guard
            let (pass, prepared) = self.prepareTile(
              space, on: screen, focusing: true, report: &frames)
          else { return nil }
          var guarded = prepared
          guarded.selection = selection
          guarded.start = start
          return (pass, guarded)
        }, apply: { _ = self.applyTiles($0, $1, revealed: $2, report: &frames) })
      self.session = next
      if self.session.scheduleReflow(after: &frames) { self.scheduleReflow() }
      if frames.hasCompletedResizes, !self.stale(since: start),
        !self.session.finishResizes(frames, desktop: desk)
      {
        self.onReport("Could not save the resized window’s anchor")
      }
      switch result {
      case .success: self.publish()
      case .failure(.notPrepared):
        self.report("Kept focus: the window or focus changed, or the app did not respond")
      case .failure(let refusal):
        self.report { "Kept focus: " + Self.describe(refusal, label: $0) }
      }
    }
  }

  /// The worker may have finished pausing or refused startup since macOS asked to quit.
  func restoreAndStop(screens: [ScreenArea], then done: @escaping @Sendable ([String]?) -> Void) {
    perform {
      self.screens = screens
      switch QuitRestoration(
        access: AXIsProcessTrusted(), observing: self.timer != nil, paused: self.paused)
      {
      case .immediate: done(nil)
      case .recorded:
        self.restoreRecorded(screens: screens) { _, kept in done(kept) }
      case .paused:
        done(self.restorePaused(leaving: true))
      case .active:
        self.prepareForRestore()
        let labels = self.revealAll()
        self.end()
        done(labels)
      }
    }
  }

  private func prepareForRestore() {
    cancelSlide()
    if timer != nil,
      !session.prepareForRestore(
        motion: &applier, dragging: drag?.window, desktop: desktop(),
        motionIsCurrent: { !self.settling && !self.stale(since: self.motionEpoch) },
        invalidate: { self.epoch.apply(self.epoch.issue()) })
    {
      onReport("Could not save the resized window’s anchor")
    }
  }

  /// Before an update replaces Ballast: shows every window Ballast hid and stops observing,
  /// as quitting does. `done` gets, on the worker thread, the windows still hidden that hold
  /// the update back, or nil when nothing was being observed.
  func restoreForUpdate(then done: @escaping @Sendable ([String]?) -> Void) {
    perform {
      if self.paused {
        let kept = self.restorePaused(leaving: true)
        self.end()
        return done(kept)
      }
      guard self.timer != nil else { return done(nil) }
      self.prepareForRestore()
      self.session.endComparison(.interrupted, desktop: self.desktop(), revealingAll: true)
      let held = self.recovery.revealAll(
        live: self.isLive, now: ProcessInfo.processInfo.systemUptime,
        concealer: &self.concealer, screens: self.screens, client: self.axClient)
      let labels = (held + self.session.pendingComparisonReturns).map(self.displayLabel)
      self.end()
      done(labels)
    }
  }
  /// Emergency restore while nothing is observed. Forget closed and restored hides without
  /// adopting windows or changing Space order. `done` gets a report on the worker thread.
  func restoreRecorded(screens: [ScreenArea], done: @escaping @Sendable (String, [String]?) -> Void)
  {
    perform {
      guard self.timer == nil, !self.paused else {
        return done("Ballast is already managing windows", nil)
      }
      guard systemIdentity.isAvailable else {
        return done("Not restored: windows cannot be identified; their records are kept", nil)
      }
      do {
        var kept: [String] = []
        let report = try self.store.restoreRecorded { state in
          let apps = self.restoreApps(for: state.hidden)
          let alive = state.includingHiddenHosts(in: Self.aliveWindows()) {
            apps[$0.pid]?.windows[$0] != nil
          }
          let restored = state.restoreHidden(
            screens: screens, started: { apps[$0]?.started ?? Self.processStart($0) }, alive: alive,
            client: AXFrameClient(apps: apps, gate: self.gate, epoch: self.epoch))
          kept = state.hidden.map {
            let id = $0.window.id
            return ReportAudience.user.window(id, app: apps[id.pid]?.info.name)
          }
          return restored
        } onSaveError: { error in
          windowLog.error(
            "recovery state not saved: \(error.localizedDescription, privacy: .public)")
        }
        done(report, kept)
      } catch {
        return done("Not restored: \(error)", nil)
      }
    }
  }

  private func restoreApps(for records: [RecoveryRecord]) -> [pid_t: App] {
    var result: [pid_t: App] = [:]
    for pid in Set(records.map(\.window.pid)) where pid != ownPID {
      var created: AXObserver?
      guard let started = Self.processStart(pid),
        AXObserverCreate(pid, axCallback, &created) == .success, let observer = created
      else { continue }
      let running = NSRunningApplication(processIdentifier: pid)
      let element = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
      let app = App(
        info: ObservedApp(
          running: running, pid: pid, name: running?.localizedName ?? "pid \(pid)",
          bundleID: running?.bundleIdentifier),
        started: started, element: element, observer: observer)
      app.windows = Dictionary(standardWindows(app) ?? [], uniquingKeysWith: { a, _ in a })
      result[pid] = app
    }
    return result
  }

  /// After the startup handshake, main must never wait for this worker: it synchronously
  /// installs the slide mask on main before writing AX frames.
  private func perform(_ block: @escaping () -> Void) {
    sweep.perform(block)
  }

  // MARK: Worker thread

  private func isFixed(_ id: WindowID) -> Bool {
    guard let element = actionElement(id) else { return false }
    return !isResizable(element)
  }

  private func applyComparison(_ request: CompareRequest) throws(CompareRefusal) {
    guard timer != nil, !settling, plan() != nil else { throw .wrongPhase }
    let desk = desktop()
    let previous = session.comparison
    defer {
      finishComparison(previous, desktop: desk)
      publish()
    }
    switch request {
    case .toggle where previous.id == nil:
      cancelSlide()
      advanceMotion(finish: true)
    case .choose(let id, _) where previous.id == id && previous.handlesEscape:
      // The source display could have started a layout animation during picking.
      advanceMotion(finish: true)
    default: break
    }
    try request.apply(
      to: &session, desktop: desk, config: config, minimums: applier.learnedMinimums,
      isFixed: isFixed, focused: focusedWindow, tracker: self, isLive: isLiveWindow)
    if previous.id == nil, session.comparison.handlesEscape { _ = pickerWindows() }
  }

  private func interruptComparison() {
    guard session.comparison.id != nil else { return }
    session.interruptComparison(desktop: desktop())
    publish()
  }

  /// Returns the pinned target only when the resize changed the requested dimension.
  @discardableResult
  private func act(
    _ action: WindowAction, dragging: WindowID? = nil, resize pinned: ResizeTarget? = nil,
    heldSince: UInt64? = nil
  ) -> ResizeTarget? {
    guard allowsAction(dragging: dragging, heldSince: heldSince) else { return nil }
    var resize: ResizeTarget?
    if case .resize = action {
      resize = ResizeTarget.resolve(
        in: session, pinned: pinned, dragging: dragging,
        layout: layout(of: pinned?.space ?? model.focusedSpace), tracker: self)
      guard resize != nil else {
        if pinned != nil { InteractionTrace.current?.finish(.dropped) }
        return nil
      }
    }
    switch action {
    case .restoreWindowLayouts:
      cancelSlide()
      stopMotion()
      working.restore()
      session.resetLayoutOverrides(preferences: config.layouts)
      self.updates.request()
      placementPass()
      return nil
    case .toggleMaximize, .groupTrack, .splitTrack, .rotateTracks:
      adjustSession(action)
      return nil
    default: break
    }
    guard !settling else {
      refuseWhileDisplaysChange()
      return nil
    }
    let before = model
    if let dragging { model.focus(dragging) }
    // An App Bar command may come from a different display than keyboard focus.
    let source: WindowID?
    switch action {
    case .groupWindow(let id, _), .moveGroup(let id, _): source = id
    case .cycleMember(let id, _), .detachWindow(let id), .ungroup(let id): source = id
    default: source = nil
    }
    let origin = source.flatMap(model.spaceID(containing:)) ?? model.focusedSpace
    if source != nil && !isShown(origin) { return nil }
    let targets = plan()?.targets ?? []
    let context = ActionContext(
      frames: placedFrames[model.focusedSpace] ?? [],
      displays: Dictionary(uniqueKeysWithValues: targets.map { ($0.space, $0.screen.frame) }),
      resolution: setup.current?.resolution, layout: layout(of: origin))
    let previous = session.comparison
    let desk = desktop()
    defer {
      restart.finishAction(action, from: before, to: model) {
        finishComparison(previous, desktop: desk, syncFocus: false)
      }
    }
    let (step, planned) = session.beginAction(action, context: context, desktop: desk)
    var rollback = planned
    if dragging != nil {
      rollback = ActionRollback(model: before, setup: setup)
      rollback.detached = planned.detached
    }
    switch step {
    case .none:
      if dragging != nil { model = before }
      publish()
    case .focus(let id):
      InteractionTrace.interval(.focus) {
        focusLayout(id, rollback: rollback, focus: .activate)
      }
    case .show(let space):
      if let id = session.layoutFocus(for: space, action: action, desktop: desktop()) {
        model.focusSpace(space)
        InteractionTrace.interval(.focus) {
          focusLayout(id, rollback: rollback, focus: .activate)
        }
        break
      }
      InteractionTrace.interval(.spaceSwitch) {
        switchSpace(to: space, raise: true, rollback: rollback)
      }
    case .moveSpace(let target):
      let result = session.moveSpace(
        toDisplayOf: target, desktop: desktop(), config: config, working: working,
        minimums: applier.learnedMinimums)
      switch result {
      case .failure(let refusal):
        InteractionTrace.current?.finish(.refused)
        report { "Space stayed put: \(Self.describe(refusal, label: $0))" }
      case .success:
        let changed = Set(
          setup.visible.compactMap { role, id in
            rollback.visible[role] == id ? nil : id
          })
        for id in changed {
          for tile in placedFrames[id] ?? [] { applier.cancelMotion(tile.window) }
        }
        tilePass(only: changed)
      }
    case .send(let id, let from, _, let to, let follow):
      send(id, from: from, to: to, follow: follow, rollback: rollback)
    case .drop(let drop):
      let result = session.drop(
        drop, tracker: self, desktop: desktop(), config: config, working: working,
        minimums: applier.learnedMinimums)
      switch result {
      case .failure(let refusal):
        InteractionTrace.current?.finish(.refused)
        report { "Drop cancelled: \(Self.describe(refusal, label: $0))" }
      case .success:
        let changed = session.shownSpaces(affectedBy: drop)
        for id in changed {
          for tile in placedFrames[id] ?? [] { applier.cancelMotion(tile.window) }
        }
        tilePass(only: changed)
      }
    case .arrange:
      arrangeMove(rollback)
    case .resize(let id, let axis, let delta, let edge):
      guard let resize, resize.name.window == id else { return nil }
      restart.edited(id)
      let space = model.focusedSpace
      let previous = placedFrames[space]?.first { $0.window == id }?.frame
      let changed = adjustFocused { state, input in
        state.resize(id, axis: axis, by: delta, edge: edge, in: &input)
      }
      guard changed, let current = placedFrames[space]?.first(where: { $0.window == id })?.frame
      else { return nil }
      let grewOrShrank =
        axis == .columns ? current.width != previous?.width : current.height != previous?.height
      return grewOrShrank ? resize : nil
    }
    return nil
  }

  private func arrangeMove(_ rollback: ActionRollback) {
    let result = session.arrangeDetached(
      rollback: rollback, desktop: desktop(), config: config, working: working,
      minimums: applier.learnedMinimums)
    if case .failure(let refusal) = result {
      InteractionTrace.current?.finish(.refused)
      return report { "Move cancelled: \(Self.describe(refusal, label: $0))" }
    }
    tilePass()
  }

  /// Maximize and the Track operations: they change the focused Space's session state
  /// (`SpaceLayoutState`), never a layout or the configuration. Track operations act only
  /// while the Space shows Track.
  private func adjustSession(_ action: WindowAction) {
    guard let id = model.focusTarget else { return }
    restart.edited(id)
    if action != .toggleMaximize, layout(of: model.focusedSpace) != .track {
      InteractionTrace.current?.finish(.refused)
      report("Track actions need the Track layout")
      return
    }
    adjustFocused { state, input in
      switch action {
      case .toggleMaximize:
        state.toggleMaximize(id, frame: input.frames[id])
      case .rotateTracks:
        var sizing = state.trackSizing
        sizing.orientation = sizing.orientation == .columns ? .rows : .columns
        state.setTrackSizing(sizing)
      case .groupTrack, .splitTrack:
        let tile = input.tileID(for: id)
        let change =
          if case .groupTrack(let direction) = action {
            TrackLayout.group(state.trackSizing, input, window: tile, toward: direction)
          } else {
            TrackLayout.split(state.trackSizing, input, window: tile)
          }
        state.setTrackSizing(change.sizing)
        if let position = change.position { input.moveTrackTile(tile, to: position) }
      default: break
      }
      return true
    }
  }

  /// Arranges the focused Space once after `adjust` changes its session state or a floating
  /// frame. Returns what `adjust` returned; false when the Space is not shown or displays
  /// are changing.
  @discardableResult
  private func adjustFocused(_ adjust: (inout SpaceLayoutState, inout LayoutInput) -> Bool)
    -> Bool
  {
    WindowActions.adjustFocused(
      settling: settling, target: plan()?.targets.first { $0.space == model.focusedSpace },
      unavailable: refuseWhileDisplaysChange,
      place: { target, failures in
        var report = FrameReport()
        var changed = false
        let raised = tile(target.space, on: target.screen, report: &report, failures: &failures) {
          state, input in
          changed = adjust(&state, &input)
        }
        restack(raised.map { [$0] } ?? [])
        return changed
      },
      finish: { (failures: [WindowMessage]) in
        if !failures.isEmpty {
          self.report { label in failures.map { $0(label) }.joined(separator: "; ") }
        }
        publish()
      })
  }

  /// Starts observing. Space order, the shown Space and windows hidden by an earlier session
  /// (a crash or lost permission) come back from the recovery state before any new
  /// window is adopted. A recovery state that cannot be read, or a configuration without a
  /// Space that still holds windows not verifiably closed, starts nothing.
  private func begin(
    _ launched: [NSRunningApplication], generation: UInt64, refused: (String) -> Void
  ) {
    guard timer == nil else { return }
    if paused {
      epoch.apply(generation)
      return resumeSession(launched)
    }
    let alive = Self.aliveWindows()
    switch SessionStart.resume(
      store, config: config, identifies: systemIdentity.isAvailable, started: Self.processStart,
      alive: alive)
    {
    case .hold(let why): return refused(why)
    case .manage(let state): recovery = Recovery(state)
    }
    checkpoint = RecoveryCheckpoint()
    savedKeys.removeAll()
    session = SpaceSession(model: SpaceModel(configuration: config))
    asleep = false
    epoch.apply(generation)
    placementChange = PlacementChange()
    restart.reset()
    applier = FrameApplier()
    if let space = recovery.shown { model.focusSpace(space) }
    startTimer()
    batchingDiscovery = sessionStore.generation != nil
    for app in launched where app.activationPolicy == .regular { observe(app, alive: alive) }
    batchingDiscovery = false
    needsPlacement = false
    pruneRecovery(alive)
    placementPass(fullSweep: true)
    save()
    windowLog.info("observing \(self.apps.count) apps")
  }

  private func startTimer() {
    timer = ObservationLoop.timer { [unowned self] in reconcileAll() }
    CFRunLoopAddTimer(runLoop, timer, .defaultMode)
    observeDesktop()
  }

  private func closedForPause(_ id: WindowID, alive: Set<WindowID>?) -> Bool {
    guard let app = apps[id.pid] else { return false }
    if app.info.running?.isTerminated == true { return true }
    guard let host = app.routes.recoveryTarget(of: id), let alive, !alive.contains(host),
      let listing = gate.complete(id.pid, { standardWindows(app) })
    else { return false }
    return app.routes.closedForPause(id, alive: alive, listed: listing.map(\.0)) { member in
      guard let known = app.windows[member] else { return false }
      return listing.contains { $0.0 == member && CFEqual(known, $0.1) }
    }
  }

  private func hiddenForRestore(_ app: App?) -> Bool {
    guard let app, app.info.running?.isHidden != true else { return true }
    let hidden: Bool? = attribute(app.element, kAXHiddenAttribute)
    return hidden != false
  }

  private func restorePaused(leaving: Bool) -> [String] {
    session.endComparison(.interrupted, desktop: desktop(), revealingAll: true)
    let alive = Self.aliveWindows()
    let pending = recovery.pruneForPause(started: Self.processStart, alive: alive) { tile, old in
      guard self.apps[tile.pid]?.routes.isGrouped(tile) == true, self.key(tile) == old,
        !self.closedForPause(tile, alive: alive)
      else { return nil }
      return self.key(tile)
    }
    for id in concealer.concealed.keys where closedForPause(id, alive: alive) {
      concealer.forget(id)
    }
    // Leftovers may have become reachable since discovery. Look them up without adopting
    // other windows or applying any rules until Resume.
    var owners = apps
    if !recovery.leftover.hidden.isEmpty {
      owners.merge(restoreApps(for: recovery.leftover.hidden)) { _, fresh in fresh }
    }
    let liveTiles = concealer.concealed.keys
    let client = RoutedClient(AXFrameClient(apps: owners, gate: gate, epoch: epoch)) { id in
      if liveTiles.contains(id) { return self.verifiedTarget(id) }
      guard let tile = pending[id] else { return id }
      guard self.verifiedTarget(tile) == id, let known = self.apps[id.pid]?.windows[id],
        let current = owners[id.pid]?.windows[id], CFEqual(known, current)
      else { return nil }
      return id
    }
    let kept = recovery.revealForPause(
      live: { owners[$0.pid]?.started == $0.started && !liveTiles.contains($0.id) },
      concealer: &concealer,
      appHidden: { self.hiddenForRestore(owners[$0.pid]) }, screens: screens, client: client,
      leaving: leaving)
    session.overflowed = overflowed.filter { concealer.concealed[$0] != nil }
    save()
    return (kept + session.pendingComparisonReturns).map(displayLabel)
  }

  private func resumeSession(_ launched: [NSRunningApplication]) {
    let alive = Self.aliveWindows()
    for (pid, app) in apps where app.info.running?.isTerminated == true {
      terminated(pid)
    }
    awaitingOwner.removeAll()
    for app in apps.values { reconcile(app, alive: alive) }
    for app in launched where app.activationPolicy == .regular { observe(app, alive: alive) }
    pruneRecovery(alive)
    let failed = session.resume(
      focused: focusedWindow(), displays: displays, saved: config.mappings, desktop: desktop())
    paused = false
    startTimer()
    guard let failed else { return publish() }
    session.endComparison(.interrupted, desktop: desktop())
    _ = retryRecovery()
    applyPlacement(fullSweep: true)
    if !failed.isEmpty {
      report { "Resumed tiling. Could not hide: " + failed.map($0).joined(separator: ", ") }
    }
  }

  /// Stops observing. The recovery state is saved first, so the next observation session
  /// puts windows back into their Spaces instead of adopting them twice.
  private func end() {
    guard timer != nil || paused else { return }
    paused = false
    // Access may already be gone. Don't repeat a quit/update restore after revealing all.
    session.interruptComparison(desktop: desktop())
    save()
    suspend()
    for pid in Array(apps.keys) { forget(pid) }
    awaitingOwner.removeAll()
    windowLog.info("observation suspended")
    publish()
  }

  private func suspend() {
    guard let timer else { return }
    cancelSlide()
    stopMotion()
    CFRunLoopTimerInvalidate(timer)
    self.timer = nil
    updates = ObserverUpdates()
    stopObservingDesktop()
    if let settleTimer { CFRunLoopTimerInvalidate(settleTimer) }
    settleTimer = nil
    if let reflowTimer { CFRunLoopTimerInvalidate(reflowTimer) }
    reflowTimer = nil
    attachedWatch = nil
    clearDrag()
    setOutline(nil)
    placementChange = PlacementChange()
    asleep = false
  }

  // Show Desktop transforms windows without necessarily changing their AX frames or focus.
  private func observeDesktop() {
    if dock?.app.isTerminated == true {
      stopObservingDesktop()
      refreshOutline()
    }
    guard dock == nil,
      let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
        .first
    else { return }
    let pid = app.processIdentifier
    var created: AXObserver?
    guard let started = Self.processStart(pid),
      AXObserverCreate(pid, axCallback, &created) == .success, let observer = created
    else { return }
    let element = AXUIElementCreateApplication(pid)
    let registered = gate.discover(
      pid, started: started, sweep: sweep, trusted: AXIsProcessTrusted
    ) {
      DesktopOutline.Event.allCases.allSatisfy { event in
        gate.askAX(pid, category: .notification) {
          gate.message(to: element) {
            AXObserverAddNotification(observer, element, event.rawValue as CFString, refcon)
          }
        } == .success
      }
    }
    guard registered == true else { return }
    dock = (app, observer)
    CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(observer), .defaultMode)
  }

  private func stopObservingDesktop() {
    guard let dock else { return }
    CFRunLoopRemoveSource(runLoop, AXObserverGetRunLoopSource(dock.observer), .defaultMode)
    self.dock = nil
    desktopOutline = DesktopOutline()
  }

  private func observedPID(_ running: NSRunningApplication) -> pid_t? {
    let pid = running.processIdentifier
    if pid > 0 { return apps[pid]?.info.running == running ? pid : nil }
    return apps.first { $0.value.info.running == running }?.key
  }

  private func observe(
    _ running: NSRunningApplication, alive: Set<WindowID>?, isPoll: Bool = false
  ) {
    guard !running.isTerminated else {
      awaitingOwner.remove(running)
      return
    }
    guard
      let pid = WindowTracker.ownerPID(
        reported: running.processIdentifier, windows: alive,
        matches: { NSRunningApplication(processIdentifier: $0) == running }),
      gate.isAvailable(pid),
      let started = Self.processStart(pid)
    else {
      // Retry before adoption: without a start time a survivor could take a new rule's Space.
      awaitingOwner.insert(running)
      return
    }
    awaitingOwner.remove(running)
    if let previous = apps[pid], previous.started != started { terminated(pid) }
    guard pid != ownPID, apps[pid] == nil else { return }
    let info = ObservedApp(
      running: running, pid: pid, name: running.localizedName ?? "pid \(pid)",
      bundleID: running.bundleIdentifier)
    var created: AXObserver?
    guard AXObserverCreate(info.pid, axCallback, &created) == .success, let observer = created
    else {
      awaitingOwner.insert(running)
      windowLog.info("pid \(pid): awaiting AX observer")
      return
    }
    let element = AXUIElementCreateApplication(info.pid)
    AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
    let app = App(info: info, started: started, element: element, observer: observer)
    apps[info.pid] = app
    CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(observer), .defaultMode)
    reconcile(app, alive: alive, isPoll: isPoll)
  }

  private func forget(_ pid: pid_t) {
    guard let app = apps.removeValue(forKey: pid) else { return }
    slides.revalidateSnapshots(pid) { _ in nil }
    // Suspending observation for an update does not end the owner's cooldown.
    CFRunLoopRemoveSource(runLoop, AXObserverGetRunLoopSource(app.observer), .defaultMode)
  }

  private func terminated(_ pid: pid_t) {
    guard let app = apps[pid] else { return }
    restart.terminated(pid)
    let delta = app.routes.terminate()
    gate.forget(pid)
    forget(pid)
    apply(delta, reason: "app quit")
  }

  private func currentTile(
    _ element: AXUIElement, in app: App, acceptsAttached: (WindowID) -> Bool
  ) -> (id: WindowID, attached: Bool)? {
    guard let host = windowID(element, pid: app.info.pid), let current = app.windows[host],
      CFEqual(current, element), let tile = app.routes.tile(for: host),
      model.spaceID(containing: tile) != nil
    else { return nil }
    let attached = model.isAttached(tile)
    guard !attached || acceptsAttached(tile), verifiedTarget(tile) == host else { return nil }
    return (tile, attached)
  }

  /// A hand-moved attached window follows the Space shown on the display it was dropped on.
  /// Only a settled move counts: the final notification can arrive after the button is up.
  private func reattachMoved(_ id: WindowID) {
    attachedWatch = nil
    guard !settling, !Self.buttonDown, concealer.concealed[id] == nil,
      let from = model.spaceID(containing: id), isShown(from), let frame = liveFrame(id),
      let target = shownSpace(at: frame), restart.moveAttached(id, to: target, model: &model)
    else { return }
    windowLog.info("attached \(self.label(id), privacy: .public) moved to \(target)")
    save()
    publish()
  }

  /// The Space shown on the display under the middle of `frame`.
  private func shownSpace(at frame: CGRect) -> SpaceID? {
    let middle = CGPoint(x: frame.midX, y: frame.midY)
    return plan()?.targets.first { $0.screen.frame.contains(middle) }?.space
  }

  /// A move seen with the button held waits for the release, like a member drag does.
  private func watchAttachedMove(_ id: WindowID) {
    guard attachedWatch == nil else { return }
    if !settling, concealer.concealed[id] == nil { restart.titles.cancel(id) }
    attachedWatch = id
    let timer = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + Self.attachedPoll, Self.attachedPoll, 0, 0
    ) { [unowned self] timer in
      guard self.timer != nil, let watched = attachedWatch else {
        return CFRunLoopTimerInvalidate(timer)
      }
      guard !Self.buttonDown else { return }
      CFRunLoopTimerInvalidate(timer)
      reattachMoved(watched)
    }
    CFRunLoopAddTimer(runLoop, timer, .defaultMode)
  }

  private static let attachedPoll: CFTimeInterval = 1.0 / 30

  private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

  private func observedApp(for element: AXUIElement) -> App? {
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success else { return nil }
    return apps[pid]
  }

  fileprivate func handle(_ element: AXUIElement, _ notification: String) {
    switch WindowNotification(notification, paused: timer == nil) {
    case .ignore: return
    case .desktop(.enter):
      desktopOutline.receive(.enter)
      setOutline(nil)
    case .desktop(.exit):
      desktopOutline.receive(.exit)
      refreshOutline()
    case .application(let steps):
      guard let app = observedApp(for: element) else { return }
      for step in steps {
        switch step {
        case .logApp:
          windowLog.info("pid \(app.info.pid): \(notification, privacy: .public)")
        case .logWindow: logWindow(app, element, notification)
        case .invalidateBars: app.discovery.invalidateBars()
        case .reconcileCreated: reconcile(app, alive: Self.aliveWindows(), created: element)
        case .reconcile: reconcile(app, alive: Self.aliveWindows())
        case .visibilityChanged: appVisibilityChanged(app)
        case .focus: updates.requestFocus(from: app.info.pid)
        case .refreshOutline: refreshOutline()
        }
      }
    case .window(let event):
      guard let app = observedApp(for: element) else { return }
      if event.isGeometry,
        applier.isMotionEcho(
          pid: app.info.pid, buttonDown: Self.buttonDown,
          matches: { actionElement($0) == element && !session.isComparing($0) })
      {
        return
      }
      let current = currentTile(element, in: app) {
        event.acceptsAttached(watchingTitle: restart.titles.contains($0))
      }
      let tile = current.map {
        WindowEvent.Tile(
          $0.id, attached: $0.attached, comparing: session.isComparing($0.id),
          dragging: drag?.window == $0.id, outlined: outline?.window == $0.id)
      }
      let action = event.action(
        for: tile, buttonDown: current?.attached == true && Self.buttonDown,
        concealment: current.flatMap { concealer.concealed[$0.id]?.method }, settling: settling)
      perform(action, event: event, in: app, element: element, notification: notification)
    }
  }

  private func perform(
    _ action: WindowEvent.Action, event: WindowEvent, in app: App, element: AXUIElement,
    notification: String
  ) {
    switch action {
    case .ignore: return
    case .checkComparison(let id, let outlined):
      checkComparisonPanes(id)
      if outlined { refreshOutline() }
    case .watchMove(let id): watchAttachedMove(id)
    case .reattach(let id): reattachMoved(id)
    case .minimize(let id):
      refreshPickerVisibility(app)
      if let id {
        applier.cancelMotion(id)
        noteMinimize(id)
      }
      logWindow(app, element, notification)
      refreshOutline()
    case .readTitle(let id):
      let read: Result<String?, FrameError> = self.read(element, kAXTitleAttribute)
      guard case .success(let value) = read else { return }
      let title = value ?? ""
      guard let host = actionTarget(id), app.routes.updateTitle(title, of: host) else { return }
      restart.titleChanged(in: app.info.bundleID)
      if restart.titleChanged(id, title: title, model: &model) { applyPlacement() }
      publish()
    case .checkParking(let id):
      if isImmersive(id) { return }
      if case .success(let frame) = gatedFrame(element),
        concealer.noteParkedMove(id, frame: frame, screens: screens)
      {
        needsPlacement = true
      }
    case .readFrame(let id, let tryLiveDrag):
      if isImmersive(id) { return }
      if tryLiveDrag, sampleDrag(notified: true) { return }
      let fullscreen: Bool? = attribute(element, "AXFullScreen")
      if event.checksFloatReturn(fullscreen: fullscreen) { noteFloatReturn(id) }
      guard case .success(let frame) = gatedFrame(element) else {
        return logWindow(app, element, notification)
      }
      if app.info.running?.isActive == true, screens.contains(where: { $0.frame == frame }) {
        return
      }
      let before = applier.applied(id)
      if WindowEvent.recordsFrame(settling: settling, concealed: concealer.concealed[id] != nil),
        Self.noteFrame(
          id, frame: frame, fullscreen: fullscreen == true, applier: &applier, restart: restart)
          == .user
      {
        logWindow(app, element, fullscreen == true ? "fullscreen" : "changed by user")
        if fullscreen != true { noteDrag(id, at: frame, from: before) }
      }
      switch WindowEvent.feedback(dragging: drag?.window == id, outlined: outline?.window == id) {
      case .updateDrag: updateDrag(frame)
      case .refreshOutline: refreshOutline()
      case .ignore: break
      }
    }
  }

  /// AX can deliver the final move or resize after mouse-up. Only drag tracking needs a button.
  static func noteFrame(
    _ id: WindowID, frame: CGRect, fullscreen: Bool, applier: inout FrameApplier,
    restart: SessionDiscovery
  ) -> FrameChange {
    let change = applier.note(id, frame: frame)
    if change == .user, !fullscreen { restart.edited(id) }
    return change
  }

  /// Starts following a hand drag of `id`: a change only a held left button under the
  /// pointer can make. Programmatic moves, Ballast's own writes and windows of hidden Spaces
  /// never start one.
  private func noteDrag(_ id: WindowID, at frame: CGRect, from before: CGRect?) {
    guard drag == nil, Self.buttonDown, !isImmersive(id),
      let pointer = CGEvent(source: nil)?.location,
      let space = model.spaceID(containing: id), isShown(space),
      let start = before ?? placedFrames[space]?.first(where: { $0.window == id })?.frame
    else { return }
    let gesture = WindowDrag(
      window: id, start: start, end: frame, pointer: pointer, mouseDown: mouseDown.withLock { $0 })
    guard gesture.canStart, let plan = plan() else { return }
    dragEpoch = epoch.issued
    dragResize = ResizeTarget(
      session, window: id, space: space, layout: layout(of: space), tracker: self)
    drag = gesture
    dragSampler = DragSampler()
    dragDisplays = plan.targets.map { ($0.space, $0.screen.frame) }
    let timer = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + Self.dragPoll, Self.dragPoll, 0, 0
    ) { [unowned self] _ in
      InteractionTrace.interval(.drag) {
        _ = sampleDrag(notified: false)
      }
    }
    dragTimer = timer
    CFRunLoopAddTimer(runLoop, timer, .defaultMode)
  }

  /// Only runs during a hand drag. Track even apps that coalesce AX move notifications.
  private static let dragPoll: CFTimeInterval = 1.0 / 240

  private static var buttonDown: Bool {
    CGEventSource.buttonState(.combinedSessionState, button: .left)
  }

  /// Only a notification with missing live bounds needs the normal AX frame path.
  private func sampleDrag(notified: Bool) -> Bool {
    guard let drag else { return true }
    switch dragSampler.sample(
      drag, notified: notified, buttonDown: Self.buttonDown,
      pointer: CGEvent(source: nil)?.location, liveFrame: liveFrame)
    {
    case .release: endDrag()
    case .hide: setOutline(nil)
    case .skip: break
    case .readAX: return false
    case .preview(let frame, let pointer): updateDrag(frame, pointer: pointer)
    }
    return true
  }

  private func updateDrag(_ frame: CGRect, pointer: CGPoint? = CGEvent(source: nil)?.location) {
    guard var drag, !settling, !stale(since: dragEpoch), let pointer,
      let space = model.spaceID(containing: drag.window).flatMap(model.space), isShown(space.id)
    else { return setOutline(nil) }
    let moved = drag.needsPreview(frame: frame, pointer: pointer, outline: outline)
    guard let targets = spaceBar.preview(moved: moved) else { return }
    if moved {
      drag.end = frame
      drag.pointer = pointer
      self.drag = drag
    }
    let frames = placedFrames[space.id] ?? []
    let target = drag.dropTarget(
      space: space.id, frames: frames, floats: space.floating,
      floating: space.floating.contains(drag.window) || layout(of: space.id) == .floating,
      displays: dragDisplays, spaceBar: targets)
    var next = preview
    let freeMove: Bool
    if case .display(let id) = target {
      freeMove = space.floating.contains(drag.window) || layout(of: id) == .floating
    } else {
      freeMove = false
    }
    if target != dragTarget || freeMove {
      dragTarget = target
      switch target {
      case .tile(let id):
        next = frames.first(where: { $0.window == id }).map {
          DropPreview(frame: liveFrame(id) ?? $0.frame, window: id)
        }
      case .spaceBar(_, let rect):
        next = DropPreview(frame: rect.insetBy(dx: -2, dy: -2), window: nil)
      case .display(let id):
        if freeMove, let screen = screens.first(where: { $0.frame.contains(pointer) }) {
          let (area, _) = LayoutGeometry.workArea(
            bounds: screen.visible, reserved: screen.reserved(autoHide: config.barAutoHide),
            gap: CGFloat(config.innerGap),
            outerGap: layout(of: id) == .monocle && !config.layouts.monocleUseGaps
              ? 0 : CGFloat(config.outerGap))
          let landing = LayoutGeometry.reachable(
            frame, in: area, minimum: .zero, preferences: config.layouts)
          next = DropPreview(frame: landing, window: drag.window)
        } else {
          next = landingFrame(for: drag, to: id).map {
            DropPreview(frame: $0, window: drag.window)
          }
        }
      case nil:
        next = nil
      }
    }
    setOutline(WindowFrame(drag.window, frame), destination: next)
  }

  /// Project the actual destination layout once on entry, without touching its live state.
  private func landingFrame(for drag: WindowDrag, to id: SpaceID) -> CGRect? {
    guard let space = model.space(id),
      let resolved = setup.current?.resolution.spaces[id],
      let screen = plan()?.targets.first(where: { $0.space == id })?.screen
    else { return nil }
    var frames: [WindowID: CGRect] = [:]
    for tile in placedFrames[id] ?? [] { frames[tile.window] = tile.frame }
    for window in space.windows where concealer.concealed[window] != nil {
      frames[window] = concealer.concealed[window]?.restore
    }
    var members = space.windows.filter { frames[$0] != nil && isPresent($0) }
    members.append(drag.window)
    frames[drag.window] = drag.end
    let input = layoutInput(screen, windows: members, floating: space.floating, frames: frames)
    var state = session.layoutState(for: id, resolved: resolved, config: config)
    state.select(working.layout(of: id, resolved: resolved))
    return state.arrange(input, in: space, focus: drag.window).frame(revealing: drag.window)
  }

  private func clearDrag() {
    if let dragTimer { CFRunLoopTimerInvalidate(dragTimer) }
    dragTimer = nil
    drag = nil
    dragResize = nil
    dragTarget = nil
    dragDisplays = []
    if preview != nil { setOutline(outline) }
  }

  private func endDrag() {
    guard var drag else { return }
    let displays = dragDisplays
    let resize = dragResize
    clearDrag()
    defer { refreshOutline() }
    guard !settling, !stale(since: dragEpoch),
      let pointer = CGEvent(source: nil)?.location
    else {
      report("Displays changed during the drag: nothing moved")
      if !settling { tilePass(raising: false) }
      return
    }
    let id = drag.window
    guard isPresent(id), concealer.concealed[id] == nil,
      let space = model.spaceID(containing: id).flatMap(model.space), isShown(space.id),
      drag.finish(
        frame: axClient.frame(of: id), pointer: pointer, space: space.id,
        tilePass: { tilePass(raising: false, only: [$0]) },
        report: { window in report { "Could not read the final frame of \($0(window))" } })
    else { return }
    let outcome = drag.resolve(
      space: space.id, frames: placedFrames[space.id] ?? [], floats: space.floating,
      floating: space.floating.contains(id) || layout(of: space.id) == .floating,
      displays: displays, spaceBar: spaceBar.targets)
    windowLog.info("drop \(self.label(id), privacy: .public): \(String(describing: outcome))")
    switch outcome {
    case .none:
      return
    case .keep:
      guard config.layouts.floatingKeepInside || config.layouts.floatingCenterOnRecovery else {
        // No policy moves it, so record where it landed instead of running a pass.
        if let frames = placedFrames[space.id] { placedFrames[space.id] = drag.kept(in: frames) }
        return publish()
      }
    case .restore:
      break
    case .run(let actions):
      for action in actions { act(action, dragging: id, resize: resize) }
    }
    tilePass(raising: false)
  }

  private func refreshOutline(_ sample: (WindowID, AXUIElement)? = nil) {
    guard timer != nil, !settling else { return setOutline(nil) }
    guard drag == nil else { return }
    let focused = (sample ?? (try? focusedElement().get())).flatMap {
      isImmersive($0.0) ? nil : $0
    }
    keyboardFocus.withLock { $0 = focused?.0 }
    guard !desktopOutline.exposed else { return setOutline(nil) }
    let next = FocusOutline.frame(
      of: focused.map { id, element in
        let minimized: Bool? = attribute(element, kAXMinimizedAttribute)
        let fullscreen: Bool? = attribute(element, "AXFullScreen")
        return FocusOutline.Focused(
          managed: model.memberSpaceID(containing: id) != nil,
          concealed: !session.isComparing(id)
            && (concealer.concealed[id] != nil || overflowed.contains(id)),
          minimized: minimized == true, fullscreen: fullscreen == true,
          frame: try? gatedFrame(element).get())
      })
    setOutline(focused.flatMap { id, _ in next.map { WindowFrame(id, $0) } })
  }

  private func setOutline(_ next: WindowFrame?, destination: DropPreview? = nil) {
    let next = desktopOutline.visible(next)
    let destination = desktopOutline.exposed ? nil : destination
    guard next != outline || destination != preview else { return }
    outline = next
    preview = destination
    let focus = next.flatMap { frame in
      actionTarget(frame.window).map { WindowFrame($0, frame.frame) }
    }
    let drop = destination.map {
      DropPreview(frame: $0.frame, window: $0.window.flatMap(actionTarget))
    }
    onOutline(focus, drop)
  }

  private func pollOwners() -> [PollOwner] {
    observeDesktop()
    restart.tick { pid in
      guard apps[pid]?.info.running?.isTerminated == false else { return nil }
      return Self.processStart(pid)
    }
    // A launch can be missed or arrive before an app switches to regular activation policy.
    awaitingOwner.removeAll(keepingCapacity: true)
    for running in NSWorkspace.shared.runningApplications
    where running.activationPolicy == .regular && running.processIdentifier != ownPID
      && observedPID(running) == nil
    {
      awaitingOwner.insert(running)
    }
    return apps.values.map(PollOwner.observed) + awaitingOwner.map(PollOwner.launch)
  }

  private func reconcileAll() {
    guard let timer, !settling, !sweep.running else { return }
    let generation = epoch.issued
    var recovering = Set(recovery.leftover.hidden.lazy.map(\.window.pid))
    for space in recovery.leftover.spaces {
      recovering.formUnion(space.windows.lazy.map(\.pid))
      recovering.formUnion(space.attached.lazy.map(\.pid))
    }
    sweep.start(
      owners: pollOwners,
      priority: { owner in
        guard case .observed(let app) = owner else { return true }
        return !app.complete || app.discovery.awaiting || app.notifications.needsRetry
          || !app.pendingTargets.isEmpty || recovering.contains(app.info.pid)
      },
      isCurrent: { [unowned self] in
        self.timer === timer && !settling && !stale(since: generation)
      },
      poll: updates.poll,
      snapshot: { [unowned self] in
        session.comparison.handlesEscape ? pickerWindows() : Self.aliveWindows()
      }, scan: pollOwner, finish: finishPoll)
  }

  private func pollOwner(_ owner: PollOwner, alive: Set<WindowID>?) {
    batchingDiscovery = sessionStore.generation != nil
    defer { batchingDiscovery = false }
    switch owner {
    case .observed(let app):
      let pid = app.info.pid
      guard apps[pid] === app else { return }
      if app.info.running?.isTerminated == true {
        terminated(pid)
      } else {
        reconcile(app, alive: alive, isPoll: true)
      }
    case .launch(let running):
      guard awaitingOwner.contains(running) else { return }
      observe(running, alive: alive, isPoll: true)
    }
  }

  private func finishPoll(_ alive: Set<WindowID>?) {
    // A takeover that failed is retried here, also when the listing did not change.
    pruneRecovery(alive)
    var returned = false
    if !settling {
      let plan = plan()
      switch placementChange.retry(arrangement: setup.current, plan: plan) {
      case .snapshot:
        let start = epoch.issued
        guard !epoch.settling else { break }
        let previous = DisplaySnapshot(displays: displays, screens: screens)
        DispatchQueue.main.async {
          let fresh = DisplaySnapshot(
            displays: ActiveDisplays.snapshot(), screens: Controller.screens())
          if fresh.replaces(previous, epoch: self.epoch, since: start) {
            self.displaysChanged(fresh.displays, screens: fresh.screens)
          }
        }
      case .placement:
        needsPlacement = false
        placementPass(fullSweep: true)
        return publish()
      case .none:
        if plan != nil, case .returning = session.comparison.phase {
          returned = session.endComparison(
            .interrupted, desktop: desktop(), pollAt: ProcessInfo.processInfo.systemUptime)
        }
      }
    }
    checkComparisonPanes()
    checkComparisonFocus()
    let required = retryRecovery() || returned || needsPlacement
    if required || sessionStore.generation != nil {
      applyPlacement(required: required, fullSweep: true)
    }
    needsPlacement = false
    // Listed state changes (tab switches, other Spaces) without a delta; refresh the menu too.
    publish()
  }

  /// Keep a pending takeover through the same WindowServer gaps the tracker tolerates.
  private func pruneRecovery(_ alive: Set<WindowID>?) {
    let retained = recovery.leftover.includingHiddenHosts(in: alive) {
      apps[$0.pid]?.windows[$0] != nil
    }
    if let retained { recovery.prune(started: Self.processStart, alive: retained) }
  }

  /// Coalesce creation bursts and leave persistent failures to the normal poll.
  private func retryDiscovery(_ app: App, delay: CFTimeInterval = 0.05) {
    guard !app.discoveryRetryPending, delay <= 0.4 else { return }
    app.discoveryRetryPending = true
    let retry = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0
    ) { [weak self, weak app] _ in
      guard let self, let app else { return }
      guard self.timer != nil, self.apps[app.info.pid] === app, app.discovery.awaiting,
        self.gate.isAvailable(app.info.pid)
      else {
        app.discoveryRetryPending = false
        return
      }
      self.reconcile(app, alive: Self.aliveWindows())
      self.refreshOutline()
      app.discoveryRetryPending = false
      if app.discovery.awaiting { self.retryDiscovery(app, delay: delay * 2) }
    }
    CFRunLoopAddTimer(runLoop, retry, .defaultMode)
  }

  /// Discovers `app`'s windows. A listing in which any request timed out or was skipped counts
  /// as no answer: nothing is closed, unlisted, ignored or adopted on it.
  private func reconcile(
    _ app: App, alive: Set<WindowID>?, created: AXUIElement? = nil, isPoll: Bool = false,
    forFocus: Bool = false
  ) {
    var discovery = app.discovery
    let wasComplete = app.complete
    var routes = app.routes
    var windows: [WindowID: AXUIElement] = [:]
    var decisions: [WindowID: Adoption] = [:]
    var attachedSpaces: [WindowID: SpaceID] = [:]
    var fixed: Set<WindowID> = []
    var titleChanged = false
    var titles = restart.titles
    var changedTitles: [WindowID: String] = [:]
    var direct = created
    var notifications = app.notifications
    let sampleFocus = created == nil && app.info.running?.isActive == true
    let change = gate.discover(
      app.info.pid, started: app.started, sweep: forFocus ? nil : sweep, trusted: AXIsProcessTrusted
    ) { () -> NativeTabRouting<AXUIElement>.Change? in
      notifications.register(app.info.pid, gate: gate) { name in
        gate.message(to: app.element) {
          AXObserverAddNotification(app.observer, app.element, name as CFString, refcon)
        }
      }
      app.complete = true
      if sampleFocus {
        direct = attribute(app.element, kAXFocusedWindowAttribute)
      }
      guard
        let listing = standardWindows(
          app, discovery: &discovery, direct: direct, isPoll: isPoll)
      else {
        return nil
      }
      windows = Dictionary(listing, uniquingKeysWith: { a, _ in a })
      let replaced = Set(
        windows.compactMap { id, element -> WindowID? in
          guard let previous = app.windows[id], !CFEqual(previous, element) else { return nil }
          return id
        })
      let bars = discovery.tabBars(for: windows) { self.attribute($0, $1) }
      let change = routes.reconcile(
        listed: listing.map(\.0), alive: alive, replaced: replaced, afterPause: paused,
        listing: discovery.listing,
        orderedOut: { self.orderedOut($0, in: app) },
        confirmedBarless: { app.complete && discovery.confirmedBarless($0) }, bar: { bars[$0] })
      for (host, element) in windows {
        guard let id = routes.tile(for: host) else { continue }
        let added = change.delta.added.contains(id)
        guard paused || added || change.retargeted.contains(id) || routes.isGrouped(id) else {
          continue
        }
        let title: String? = attribute(element, kAXTitleAttribute)
        if added {
          let identity = WindowKey(pid: host.pid, started: app.started, number: host.number)
          let type = WindowClassifier.decision(for: attribute(element, kAXSubroleAttribute))
          let resizable = type != .floating && isResizable(element)
          if !resizable { fixed.insert(id) }
          var home = model.focusedSpace
          if type == .floating, case .success(let frame) = gatedFrame(element),
            let space = shownSpace(at: frame)
          {
            home = space
          }
          let decision = recovery.listingDecision(for: identity) {
            if type == .attached { return .attach }
            let bundleID = app.info.bundleID
            let needsIdentifier = config.appRules.contains {
              $0.bundleID == bundleID && $0.match?.field == .identifier
            }
            let identifier: String? =
              needsIdentifier ? attribute(element, kAXIdentifierAttribute) : nil
            let opening = titles.opening(
              id, config: config, bundleID: bundleID, resizable: resizable, title: title,
              identifier: identifier, home: home)
            if type == .floating, case .place(nil, _) = opening {
              return .place(space: home, floating: true)
            }
            return opening
          }
          decisions[id] = type == .attached ? .attach : decision
          // A new attached window belongs to the Space shown where it opened.
          if decisions[id] == .attach, case .success(let frame) = gatedFrame(element),
            let space = shownSpace(at: frame)
          {
            attachedSpaces[id] = space
          }
        } else if model.spaceID(containing: id) == nil {
          continue
        }
        if routes.updateTitle(title ?? "", of: host) {
          titleChanged = true
          if !added, titles.contains(id) { changedTitles[id] = title ?? "" }
        }
        if app.windows[host] == nil || replaced.contains(host) {
          for name in Self.windowNotifications {
            gate.send(Self.owner(element), category: .notification) {
              gate.message(to: element) {
                AXObserverAddNotification(app.observer, element, name as CFString, refcon)
              }
            }
          }
        }
      }
      return change
    }
    guard !isPoll || (!epoch.settling && app.info.running?.isTerminated != true) else {
      app.complete = false
      restart.changed()
      return
    }
    guard let change else {
      if let created {
        app.discovery.remember(created)
        windowLog.info("Window discovery deferred: incomplete AX listing")
      }
      app.complete = false
      if wasComplete { restart.changed() }
      return
    }
    app.notifications = notifications
    if sampleFocus { updates.activeWindow = direct }
    recovery.retarget(change.retargeted, from: key) { id in
      guard let host = routes.recoveryTarget(of: id) else { return nil }
      return WindowKey(pid: host.pid, started: app.started, number: host.number)
    }
    discovery.forget(change.closed)
    app.discovery = discovery
    if !isPoll, direct != nil, discovery.awaiting { retryDiscovery(app) }
    if sessionStore.trackingGeneration != nil {
      for id in change.changedOwners { restart.edited(id) }
    }
    if change.delta.listingChanged || !change.retargeted.isEmpty {
      slides.revalidateSnapshots(app.info.pid) { id in
        change.changedOwners.contains(id) ? nil : routes.name(of: id)?.target
      }
    }
    app.routes = routes
    titles.reconcile(change, decisions: decisions)
    restart.titles = titles
    for (id, title) in changedTitles {
      if restart.titleChanged(id, title: title, model: &model) { needsPlacement = true }
    }
    for id in change.closed { app.windows[id] = nil }
    app.windows.merge(windows) { _, new in new }
    var delta = change.delta
    app.excluded.subtract(delta.removed)
    app.excluded.formUnion(delta.added.filter { decisions[$0] == nil })
    delta.added.removeAll { decisions[$0] == nil }
    app.pendingTargets.subtract(delta.removed)
    app.pendingTargets.formUnion(change.retargeted.filter { model.spaceID(containing: $0) != nil })
    let completeListing = app.complete
    if sessionStore.generation != nil {
      app.complete =
        completeListing && app.excluded.allSatisfy { routes.name(of: $0)?.target != nil }
        && model.spaces.allSatisfy { space in
          space.windows.allSatisfy {
            $0.pid != app.info.pid || routes.name(of: $0)?.target != nil
              || delta.removed.contains($0)
          }
        }
      if app.complete != wasComplete || !change.retargeted.isEmpty {
        restart.changed()
      } else if titleChanged {
        restart.titleChanged(in: app.info.bundleID)
      }
    }
    apply(
      delta, reason: "pid \(app.info.pid)", decisions: decisions, attachedSpaces: attachedSpaces,
      fixed: fixed, closingProcess: completeListing ? app.started : nil)
    for id in delta.detached.keys where concealer.concealed[id] != nil {
      app.pendingTargets.insert(id)
    }
    guard !paused else { return }
    if timer != nil,
      session.reflows.recover(
        from: discovery.listing, listed: routes.listed, shown: setup.visible.values,
        settling: settling)
    {
      scheduleReflow()
    }
    if !change.retargeted.isEmpty || !app.pendingTargets.isEmpty {
      targetsChanged(change.retargeted, in: app)
    } else if titleChanged, delta.isEmpty {
      publish()
    }
  }

  /// Keep the last tile unless it depended on a cancelled resize. Save the new physical
  /// key before any parking write.
  private func targetsChanged(_ changed: [WindowID], in app: App) {
    var cancelled = FrameReport()
    for id in changed where model.spaceID(containing: id) != nil || concealer.concealed[id] != nil {
      if drag?.window == id { clearDrag() }
      if outline?.window == id { setOutline(nil) }
      applier.cancelMotion(id, report: &cancelled)
      app.pendingTargets.insert(id)
    }
    guard !paused, !settling, !screens.isEmpty else { return publish() }
    defer {
      if session.scheduleReflow(after: &cancelled) { scheduleReflow() }
    }
    guard save() else { return publish() }
    let client = axClient
    for id in app.pendingTargets {
      // Compare owns the frame until the pane has returned, even on a hidden Space.
      if session.isComparing(id) {
        app.pendingTargets.remove(id)
        continue
      }
      guard isConcealable(id) else { continue }
      let space = model.spaceID(containing: id)
      let inactive = session.isInactiveMember(id, desktop())
      if concealer.concealed[id] != nil {
        if space == nil || (isShown(space) && !overflowed.contains(id) && !inactive) {
          guard session.isRevealable(id, desktop: desktop()),
            case .success = concealer.reveal(id, screens: screens, client: client)
          else { continue }
        } else if case .failure = concealer.repark(id, screens: screens, client: client) {
          continue
        }
      } else if let space, !isShown(space) || inactive {
        guard showShownSpaces(failure: "Kept windows where they were") else { continue }
      } else if let space, !model.isAttached(id), !cancelled.interrupted.contains(id),
        isTileable(id)
      {
        guard let frame = placedFrames[space]?.first(where: { $0.window == id }) else {
          noteMinimize(id)
          app.pendingTargets.remove(id)
          continue
        }
        var report = FrameReport()
        let current = applier.read([id], client: client, report: &report)
        applier.apply(
          [frame], current: current, now: ProcessInfo.processInfo.systemUptime,
          client: client, report: &report)
        if session.scheduleReflow(after: &report) { scheduleReflow() }
        if case .failed = report.outcomes[id] { continue }
      }
      app.pendingTargets.remove(id)
    }
    publish()
  }

  private func apply(
    _ delta: WindowDelta, reason: String, decisions: [WindowID: Adoption] = [:],
    attachedSpaces: [WindowID: SpaceID] = [:],
    fixed: Set<WindowID> = [], closingProcess: Double? = nil
  ) {
    guard !delta.isEmpty else { return }
    for id in delta.replaced {
      if drag?.window == id { clearDrag() }
      applier.forget(id)
      immersiveFrames[id] = nil
    }
    restart.discover(
      delta, decisions: decisions, fixed: fixed, recovery: recovery, key: key,
      closingProcess: closingProcess)
    for id in delta.added {
      windowLog.info("\(reason, privacy: .public): opened \(id.number)")
    }
    let lostPane =
      delta.removed.contains(where: session.isComparing)
      || delta.replaced.contains(where: session.isComparing)
    var placed = session.apply(
      delta, decisions: decisions, fixed: fixed, attachedSpaces: attachedSpaces,
      recovery: &recovery, key: key)
    if lostPane {
      if settling || paused {
        session.interruptComparison(desktop: desktop())
      } else {
        session.endComparison(.interrupted, desktop: desktop())
        placed = true
      }
    }
    if !paused, !delta.added.isEmpty, retryRecovery() { placed = true }
    for id in delta.removed {
      windowLog.info("\(reason, privacy: .public): closed \(id.number)")
      if drag?.window == id { clearDrag() }
      applier.forget(id)
      immersiveFrames[id] = nil
    }
    // Batch all resume deltas before resolving displays and making one placement pass.
    guard !paused else { return }
    if !delta.added.isEmpty { checkComparisonFocus() }
    if batchingDiscovery {
      needsPlacement = needsPlacement || placed || delta.listingChanged
      return
    }
    if placed || (delta.listingChanged && sessionStore.generation != nil) {
      applyPlacement()
    } else if delta.listingChanged, !settling, setup.current != nil {
      return tilePass(raising: false)
    }
    publish()
  }

  /// Windows macOS lets Ballast resize. A refused or unanswered check counts as resizable.
  private func isResizable(_ element: AXUIElement) -> Bool {
    var settable: DarwinBoolean = true
    let result = gate.askAX(Self.owner(element)) {
      gate.message(to: element) {
        AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable)
      }
    }
    return result != .success || settable.boolValue
  }

  /// Arrange new windows on the focused Space or their rule's destination. Startup and
  /// display changes have their own placement pass once the displays are ready.
  private func applyPlacement(required: Bool = true, fullSweep: Bool = false) {
    guard !settling, plan() != nil else { return }
    if !restoreSession(fullSweep: fullSweep) {
      guard required, showShownSpaces(failure: "Kept windows where they were") else { return }
    }
    tilePass(raising: false)
  }

  /// Ordinary membership is still provisional. No activation, or extra visibility pass
  /// after a successful match. A refusal leaves the ordinary placement in effect.
  private func restoreSession(fullSweep: Bool) -> Bool {
    guard fullSweep || !sweep.running else { return false }
    guard drag == nil, case .idle = session.comparison.phase else { return false }
    let desk = desktop()
    let current = model
    let result = restart.reconcile(session: &session, desktop: desk, rename: restoreNickname) {
      self.sessionEvidence(fullSweep: fullSweep, model: current, bundles: $0)
    }
    switch result {
    case .success: return true
    case .failure(let refusal):
      report { "Kept windows where they were: \(Self.describe(refusal, label: $0))" }
    case nil: break
    }
    return false
  }

  private func restoreNickname(_ id: WindowID, _ nickname: String) {
    guard let name = name(of: id), name.nickname == nil else { return }
    restart.titles.cancel(id)
    _ = apps[id.pid]?.routes.rename(name, to: nickname)
  }

  /// Takes over the hides an earlier session left for windows that are back, when due. One
  /// still hidden stays hidden unless its Space is shown. True when any record was resolved.
  private func retryRecovery(force: Bool = false) -> Bool {
    guard !recovery.leftover.hidden.isEmpty else { return false }
    return session.retryRecovery(
      &recovery, now: ProcessInfo.processInfo.systemUptime, force: force, settling: settling,
      desktop: desktop())
  }

  /// A recorded window listed again by the process that hid it.
  private func isLive(_ key: WindowKey) -> Bool {
    guard let app = apps[key.pid], app.started == key.started,
      let id = app.routes.tile(for: key.id)
    else { return false }
    return isPresent(id)
  }

  // MARK: Window motion

  private func cancelSlide() {
    slides.requestCancel()
  }

  private var animate: Bool { !reduceMotion && drag == nil && !settling }

  /// A repeating run-loop timer coalesces missed ticks on the AX thread. No main-thread
  /// window calls or queued frames when the owner of a window is slow to answer.
  private func startMotion() {
    guard let interval = applier.motionInterval else { return }
    motionTrace = InteractionTrace.current ?? motionTrace ?? InteractionTrace.live()
    if let motionTimer {
      guard CFRunLoopTimerGetInterval(motionTimer) != interval else { return }
      CFRunLoopTimerInvalidate(motionTimer)
    } else {
      motionEpoch = epoch.issued
    }
    let tick = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + interval, interval, 0, 0
    ) { [unowned self] _ in advanceMotion() }
    motionTimer = tick
    CFRunLoopAddTimer(runLoop, tick, .defaultMode)
  }

  private func stopMotion() {
    if let motionTimer { CFRunLoopTimerInvalidate(motionTimer) }
    motionTimer = nil
    motionTrace = nil
    applier.cancelAllMotion()
  }

  private func advanceMotion(finish: Bool = false) {
    guard motionTimer != nil else { return }
    InteractionTrace.interval(.motion, using: InteractionTrace.current ?? motionTrace) {
      stepMotion(finish: finish)
    }
  }

  private func stepMotion(finish: Bool) {
    guard timer != nil, !settling, !stale(since: motionEpoch) else { return stopMotion() }
    var report = FrameReport()
    let focused = outline?.window
    let reads = TickOwnerReads()
    applier.advance(
      now: ProcessInfo.processInfo.systemUptime, client: axClient(reads: reads),
      report: &report, finish: finish, dragging: drag?.window
    ) { id in
      !self.stale(since: self.motionEpoch)
        && self.concealer.concealed[id] == nil && self.isShown(self.model.spaceID(containing: id))
        && self.isTileable(id, reads: reads)
    }
    if !stale(since: motionEpoch), session.scheduleReflow(after: &report) { scheduleReflow() }
    if report.hasCompletedResizes, !stale(since: motionEpoch) {
      if !session.finishResizes(report, desktop: desktop()) {
        onReport("Could not save the resized window’s anchor")
      }
      publish()
    }
    if !applier.isAnimating {
      stopMotion()
      refreshOutline()
    } else if let focused, drag == nil, let frame = applier.applied(focused),
      applier.destination(focused) != nil || report.outcomes[focused] != nil
    {
      setOutline(WindowFrame(focused, frame))
    }
    if report.outcomes.values.contains(where: { if case .failed = $0 { true } else { false } }) {
      onReport("Window animation: \(report.summary)")
    }
  }

  /// Tiles every shown Space with its layout on its own display, or only those in `only`.
  /// Writes nothing while the displays settle or have no screens, and stops when they change
  /// again mid-pass. `raising` brings each Space's front window forward on its display; a
  /// pass never activates an app.
  private func tilePass(
    raising: Bool = true, only spaces: Set<SpaceID>? = nil, allowSlide: Bool = true,
    retrying: Set<WindowID> = []
  ) {
    guard timer != nil else { return }
    guard !settling, let plan = plan() else {
      return refuseWhileDisplaysChange()
    }
    let start = epoch.issued
    var report = FrameReport()
    report.retrying = retrying
    var failures: [WindowMessage] = []
    var raised: [WindowID] = []
    for target in plan.targets where spaces?.contains(target.space) ?? true {
      guard !stale(since: start) else {
        failures.append { _ in "displays changed, stopped" }
        break
      }
      if let id = tile(
        target.space, on: target.screen, report: &report, failures: &failures,
        allowSlide: allowSlide)
      {
        raised.append(id)
      }
    }
    if raising, !stale(since: start) { restack(raised) }
    if !failures.isEmpty { InteractionTrace.current?.finish(.refused) }
    func summary(_ label: (WindowID) -> String) -> String {
      ([report.summary] + failures.map { $0(label) }).joined(separator: "; ")
    }
    windowLog.info("tile pass: \(summary(self.label), privacy: .public)")
    onReport("Last pass: \(summary(displayLabel))")
    publish()
  }

  private func layoutInput(
    _ screen: ScreenArea, windows: [WindowID], floating: Set<WindowID>, frames: [WindowID: CGRect]
  ) -> LayoutInput {
    LayoutInput(
      screen: screen, screens: screens, config: config, windows: windows, floating: floating,
      minimums: applier.learnedMinimums, frames: frames, anchors: session.anchors)
  }

  /// The model has already selected `id`. Arrange just its display and publish once, after
  /// either the visibility change or the rollback. Observed focus never activates an app.
  private func focusLayout(_ id: WindowID, rollback: ActionRollback, focus: LayoutFocus) {
    let space = model.focusedSpace
    guard
      session.followsFocus.contains(space) || concealer.concealed[id] != nil
        || model.space(space)?.stackGroup(containing: id) != nil
        || hiddenByEarlierSession(id)
    else {
      if focus == .activate, !desktop().activate(id, after: rollback) {
        InteractionTrace.current?.finish(.refused)
        session.model = rollback.model
        return report("Kept focus: the window did not accept focus")
      }
      return publish()
    }
    guard let display = setup.current?.display(of: space),
      let screen = screens.first(where: { $0.id == display })
    else {
      InteractionTrace.current?.finish(.refused)
      if let before = session.focusRollback(rollback, focus: focus) {
        session.model = before.model
        return report("Kept focus: no screen to place the window on")
      }
      return report("Could not arrange windows: no screen to place the window on")
    }
    var frames = FrameReport()
    var failures: [WindowMessage] = []
    let raised = tile(
      space, on: screen, report: &frames, failures: &failures, rollback: rollback,
      focus: focus)
    if !failures.isEmpty {
      InteractionTrace.current?.finish(.refused)
      let prefix =
        focus == .activate || !isShown(space) ? "Kept focus: " : "Could not arrange windows: "
      return report { label in prefix + failures.map { $0(label) }.joined(separator: "; ") }
    }
    if focus == .observed, let raised { restack([raised]) }
    publish()
  }

  /// Arranges one shown Space on its display. Its windows on other screens move there.
  /// `adjust` changes the sizing or a floating frame before arranging (a resize). Returns the
  /// window that must be in front on that display, for `restack`.
  private func tile(
    _ id: SpaceID, on screen: ScreenArea, report: inout FrameReport,
    failures: inout [WindowMessage], rollback: ActionRollback? = nil, focus: LayoutFocus = .none,
    allowSlide: Bool = true,
    adjust: (inout SpaceLayoutState, inout LayoutInput) -> Void = { _, _ in }
  ) -> WindowID? {
    guard !session.reservesLayout(id), let space = model.space(id) else { return nil }
    let start = epoch.issued
    guard
      let (pass, desk) = prepareTile(
        space, on: screen, focusing: rollback != nil, report: &report, allowSlide: allowSlide,
        adjust: adjust)
    else {
      if let rollback {
        if let before = session.focusRollback(rollback, focus: focus) {
          session.model = before.model
        }
        failures.append { Self.describe(.notPrepared, label: $0) }
      } else {
        placedFrames[id] = nil
        session.reflows.arranged(id, [], unresponsive: report.unresponsive(in: space))
      }
      return nil
    }
    var outcome: FrameOutcome?
    let result = session.place(
      pass, rollback: rollback, focus: focus, desktop: desk, resizeOutcome: { outcome },
      apply: {
        outcome = applyTiles(pass, desk, revealed: $0, report: &report)
        if stale(since: start) { outcome = nil }
      })
    if session.scheduleReflow(after: &report) { scheduleReflow() }
    if case .failure(let refusal) = result {
      failures.append { Self.describe(refusal, label: $0) }
      return nil
    }
    if report.hasCompletedResizes, !stale(since: start),
      !session.finishResizes(report, in: id, desktop: desk)
    {
      failures.append { _ in "Could not save the resized window’s anchor" }
    }
    return pass.raised
  }

  private func prepareTile(
    _ space: Space, on screen: ScreenArea, focusing: Bool, report: inout FrameReport,
    allowSlide: Bool = true,
    adjust: (inout SpaceLayoutState, inout LayoutInput) -> Void = { _, _ in }
  ) -> (LayoutPass, Desktop)? {
    let client = axClient
    guard let resolved = setup.current?.resolution.spaces[space.id] else { return nil }
    let layout = working.layout(of: space.id, resolved: resolved)
    let switching = !isShown(space.id)
    let desk = desktop()
    let candidates = space.windows.filter {
      !session.isComparing($0) && isPresent($0) && concealer.concealed[$0] == nil
        && !isImmersive($0)
        && !desk.hasCarriedPark($0)
    }
    var current = applier.read(candidates, client: client, report: &report)
    current = current.filter { id, _ in isTileable(id) }
    // A user restore can make a parked window eligible without changing the AX listing.
    for id in space.windows
    where !session.isComparing(id) && concealer.concealed[id] != nil && isConcealable(id)
      && session.isRevealable(id, desktop: desk)
    {
      current[id] = concealer.concealed[id]?.restore
    }
    report.noteSkipped(in: space, current: current, client: client)
    let members = space.windows.filter { current[$0] != nil }
    guard !members.isEmpty || focusing else { return nil }
    var input = layoutInput(screen, windows: members, floating: space.floating, frames: current)
    if !immersiveFrames.isEmpty {
      for id in members {
        if let original = immersiveFrames.removeValue(forKey: id),
          layout == .floating || space.floating.contains(id)
        {
          input.frames[id] = original
        }
      }
    }
    for id in members where apps[id.pid]?.pendingTargets.contains(id) == true {
      if let previous = placedFrames[space.id]?.first(where: { $0.window == id }) {
        input.frames[id] = previous.frame
      }
    }
    // Floating windows and repeated keyboard resizes start with the intended size,
    // while the animation below retargets from the actual frame on screen.
    if applier.isAnimating {
      for id in members {
        if let goal = applier.destination(id) { input.frames[id] = goal }
      }
    }
    let state = session.layoutState(for: space.id, resolved: resolved, config: config)
    let pass = LayoutPass(
      space: space, screen: screen.id, role: resolved.role, layout: layout, state: state,
      input: input,
      motion: applier, reads: report, adjust: adjust)
    let slide: WindowSlide?
    if switching {
      slide = self.slide(to: space.id, from: setup.visible)
    } else if allowSlide && animate {
      slide = pass.slide(
        from: state, current: current, screen: screen, concealed: concealer.concealed)
    } else {
      slide = nil
    }
    let placement = desktop(
      slide: slide, showing: switching ? space.id : nil, tiles: pass.placed, current: current)
    return (pass, placement)
  }

  private func applyTiles(
    _ pass: LayoutPass, _ desk: Desktop, revealed: [WindowID], report: inout FrameReport
  ) -> FrameOutcome? {
    var current = desk.current
    for id in revealed { current[id] = try? desk.client.frame(of: id).get() }
    let outcome = applier.apply(
      pass, current: current, now: ProcessInfo.processInfo.systemUptime, client: desk.client,
      report: &report, animated: animate && desk.slide == nil, screens: desk.screens)
    startMotion()
    return outcome
  }

  /// One pass for a settled display change, sleep or wake: re-resolves Spaces for the setup,
  /// re-hides windows the old screens left showing, hides the Spaces no display shows, tiles
  /// each shown Space on its own display and gives focus back unless the user moved on. A
  /// repeat of the same displays raises nothing. Without screens nothing is written.
  private func placementPass(fullSweep: Bool = false) {
    guard timer != nil, !settling else { return }
    let changed = setup.displaysChanged(displays, model: model, saved: config.mappings)
    guard let (plan, changed, before) = placementChange.take(changed: changed, plan: plan())
    else { return windowLog.info("no screens yet: nothing written") }
    session.endComparison(.interrupted, desktop: desktop())
    _ = retryRecovery()
    if changed { windowLog.info("setup: \(String(describing: plan.targets.map(\.space)))") }
    let start = epoch.issued
    let client = axClient
    for id in concealer.concealed.keys.sorted(by: byNumber) where isConcealable(id) {
      guard !stale(since: start) else { return }
      // showShownSpaces decides whether an uncertain window needs hiding or restoring.
      guard case .parked = concealer.concealed[id]?.method else { continue }
      if case .failure = concealer.repark(id, screens: screens, client: client) {
        windowLog.info("could not hide \(self.label(id), privacy: .public) again")
      }
    }
    guard !stale(since: start) else { return }
    let restored = restoreSession(fullSweep: fullSweep)
    if !restored {
      save()
      guard !stale(since: start), showShownSpaces(failure: "Kept windows where they were")
      else { return }
    }
    tilePass(raising: changed && !restored)
    defer { placementChange.complete(stale: stale(since: start)) }
    guard !restored, changed, case .success(let focused) = focusedElement(),
      !stale(since: start)
    else { return }
    let now = focused?.0
    let onScreen = Set(
      plan.targets.flatMap { model.space($0.space)?.windows ?? [] }
        .filter { concealer.concealed[$0] == nil })
    if let id = FocusRestore.window(
      before: before, now: now, target: model.focusTarget, onScreen: onScreen, model: model)
    {
      raise(id) {
        guard case .success(let focus) = self.focusedElement(), !self.stale(since: start)
        else { return false }
        return focus?.0 == now || focus?.0 == id
      }
    } else if let now, onScreen.contains(now) {
      model.focus(now)
      publish()
    }
  }

  /// Applies a configuration change without moving focus: when the arrangement changed, shows
  /// and tiles the shown Spaces; otherwise only the menu updates. While displays settle, the
  /// pending placement pass reads the new configuration instead.
  private func applyConfiguration(geometryChanged: Bool) {
    guard !settling else { return publish() }
    let changed = setup.displaysChanged(displays, model: model, saved: config.mappings)
    guard
      session.prepareConfigurationRetile(
        geometryChanged: geometryChanged, displaysChanged: changed, desktop: desktop())
    else { return publish() }
    if changed, !showShownSpaces(failure: "Kept windows where they were") { return publish() }
    tilePass(raising: false)
  }

  /// Shows `target` on its display, concealing what it replaces there, all or nothing
  /// (`SpaceSession.show`). On failure the reason is reported.
  private func switchSpace(to target: SpaceID, raise: Bool, rollback: ActionRollback? = nil) {
    guard let to = model.space(target) else { return }
    let rollback = rollback ?? ActionRollback(model: model, setup: setup)
    let from = rollback.model.space(rollback.model.focusedSpace)
    let desktop = desktop(slide: slide(to: target, from: rollback.visible), showing: target)
    let result = session.show(
      target, raise: raise, rollback: rollback, settling: settling, desktop: desktop)
    finishSwitch(result, to: to, from: from, selecting: [target], since: rollback.visible)
  }

  /// Once the switch commits, arrange the shown Spaces it affected.
  private func finishSwitch(
    _ result: TransitionResult, to target: Space?, from source: Space?, selecting spaces: [SpaceID],
    since before: [ScreenRole: SpaceID]
  ) {
    if case .failure = result { InteractionTrace.current?.finish(.refused) }
    switch result {
    case .failure(.settling): report("Displays are changing: stayed")
    case .failure(.noDisplay):
      report { audience, _ in
        "Stayed on \(audience.space(source)): no display to show \(audience.space(target)) on"
      }
    case .failure(let refusal):
      report { audience, label in
        "Stayed on \(audience.space(source)): \(Self.describe(refusal, label: label))"
      }
    case .success(let result):
      report { audience, _ in
        "Showing \(audience.space(target)): \(result.concealed.count) hidden, "
          + "\(result.revealed.count) shown"
      }
      // A changed scrolling anchor must not install another mask over the Space slide.
      tilePass(
        only: session.shownSpaces(affectedBy: result, selecting: spaces, since: before),
        allowSlide: false)
    }
  }

  /// The slide for showing `target` where `visible` showed another Space, when motion is on.
  private func slide(to target: SpaceID, from visible: [ScreenRole: SpaceID]) -> WindowSlide? {
    guard animate, let arrangement = setup.current,
      let role = arrangement.resolution.spaces[target]?.role,
      let screen = screens.first(where: { $0.id == arrangement.display(of: target) })
    else { return nil }
    return WindowSlide(from: visible[role], to: target, order: model.spaceOrder, screen: screen)
  }

  /// Hides the windows of Spaces no display shows and shows the shown Spaces' hidden ones,
  /// all or nothing (`SpaceSession.showShown`). False when nothing changed; the reason is
  /// reported after `prefix`.
  private func showShownSpaces(failure prefix: String) -> Bool {
    guard case .failure(let refusal) = session.showShown(desktop: desktop()) else { return true }
    InteractionTrace.current?.finish(.refused)
    report { "\(prefix): \(Self.describe(refusal, label: $0))" }
    return false
  }

  /// Finishes a send the model already made (`SpaceSession.send`), then arranges what it
  /// changed. On failure the reason is reported.
  private func send(
    _ id: WindowID, from: SpaceID, to target: SpaceID, follow: Bool, rollback: ActionRollback
  ) {
    let destination = model.space(target)
    let source = model.space(from)
    let following =
      follow ? desktop(slide: slide(to: target, from: setup.visible), showing: target) : nil
    let (sent, followed) = session.send(
      id, from: from, to: target, follow: follow, rollback: rollback, desktop: desktop(),
      following: following, config: config, working: working, minimums: applier.learnedMinimums)
    switch sent {
    case .failure(let refusal):
      InteractionTrace.current?.finish(.refused)
      return report { "Kept \($0(id)) where it was: \(Self.describe(refusal, label: $0))" }
    case .success:
      report { audience, label in "Sent \(label(id)) to \(audience.space(destination))" }
    }
    for space in [from, target] where isShown(space) {
      for tile in placedFrames[space] ?? [] { applier.cancelMotion(tile.window) }
    }
    if let followed {
      finishSwitch(
        followed, to: destination, from: source, selecting: [target, from],
        since: rollback.visible)
      return
    }
    if isShown(target) || isShown(from) { tilePass() }
  }

  private var settling: Bool { settleTimer != nil || asleep || epoch.settling }

  /// Restarts the quiet period. The first event of a burst notes the focused window.
  private func settle() {
    placementChange.noteFocus(focusedWindow())
    if let settleTimer { CFRunLoopTimerInvalidate(settleTimer) }
    let timer = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + Self.settleDelay, 0, 0, 0
    ) { [unowned self] _ in
      settleTimer = nil
      placementPass()
      refreshOutline()
    }
    settleTimer = timer
    CFRunLoopAddTimer(runLoop, timer, .defaultMode)
  }

  /// Refresh even when no layout pass follows the notification.
  private func refreshPickerVisibility(_ app: App) {
    guard session.comparison.handlesEscape, !app.windows.isEmpty else { return }
    pickerCache.invalidate()
    updates.request()
  }

  private func appVisibilityChanged(_ app: App) {
    refreshPickerVisibility(app)
    for host in app.windows.keys {
      guard let id = app.routes.tile(for: host), session.needsAppVisibilityCheck(id) else {
        continue
      }
      noteMinimize(id)
    }
  }

  /// Coming back from fullscreen or app hiding need not change the AX window list.
  private func noteFloatReturn(_ id: WindowID) {
    guard let space = model.spaceID(containing: id),
      placedFrames[space]?.contains(where: { $0.window == id }) != true,
      session.layoutState(for: space)?.hasRestoreFrame(id) == true
    else { return }
    noteMinimize(id)
  }

  /// Some apps keep a minimized window in their Accessibility list, so no listing change
  /// starts a pass. One whose state differs from its Space's arrangement schedules one
  /// reflow. A window returning to an inactive Space may now cover a new display.
  private func noteMinimize(_ id: WindowID) {
    if session.isComparing(id) { return checkComparisonPanes(id) }
    guard timer != nil, !settling, let space = model.spaceID(containing: id) else { return }
    let shown = isShown(space)
    let eligible: Bool
    if concealer.concealed[id] != nil {
      guard isConcealable(id), session.isRevealable(id, desktop: desktop()) else { return }
      if !shown || session.isInactiveMember(id, desktop()) {
        if case .failure = concealer.repark(id, screens: screens, client: axClient) {
          report { "Could not hide: \($0(id))" }
        }
        save()
        return
      }
      eligible = true
    } else {
      eligible = isTileable(id)
    }
    guard
      session.reflows.note(id, in: space, eligible: eligible, shown: shown, settling: settling)
    else { return }
    scheduleReflow()
  }

  private func scheduleReflow() {
    if let reflowTimer { CFRunLoopTimerInvalidate(reflowTimer) }
    let pass = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + Self.reflowDelay, 0, 0, 0
    ) { [unowned self] _ in
      reflowTimer = nil
      reflow()
    }
    reflowTimer = pass
    CFRunLoopAddTimer(runLoop, pass, .defaultMode)
  }

  /// Re-hide restored windows on hidden Spaces and reflow affected shown Spaces without
  /// raising or activating anything. During display changes the placement pass does this.
  private func reflow() {
    let retrying = session.reflows.retrying
    let spaces = session.reflows.take(settling: settling)
    defer { session.reflows.finishReflow() }
    guard timer != nil, !spaces.isEmpty else { return }
    if spaces.contains(where: { !isShown($0) }) {
      guard showShownSpaces(failure: "Kept windows where they were") else { return }
    }
    let shown = spaces.filter(isShown)
    if !shown.isEmpty { tilePass(raising: false, only: shown, retrying: retrying) }
  }

  private func byNumber(_ a: WindowID, _ b: WindowID) -> Bool {
    (a.pid, a.number) < (b.pid, b.number)
  }

  private func stale(since start: UInt64) -> Bool { epoch.stale(since: start) }

  private func plan() -> PlacementPlan? { session.plan(screens: screens) }

  private func isShown(_ space: SpaceID?) -> Bool { session.isShown(space) }

  /// The temporary layout for `space`, else the one the current setup saved, else Stack.
  private func layout(of space: SpaceID) -> LayoutName {
    guard let resolved = setup.current?.resolution.spaces[space] else { return .stack }
    return working.layout(of: space, resolved: resolved)
  }

  /// The window that has keyboard focus, in any app.
  private func focusedWindow() -> WindowID? { try? focusedElement().get()?.0 }

  /// System-wide focus first, then the frontmost observed app's own answer.
  private func focusedElement() -> Result<(WindowID, AXUIElement)?, FrameError> {
    let result = gate.focusedWindow(
      systemWide: AXUIElementCreateSystemWide(),
      frontmost: {
        guard let running = NSWorkspace.shared.frontmostApplication else { return .success(nil) }
        guard let pid = observedPID(running), let app = apps[pid] else {
          return .failure(.rejected)
        }
        return .success(app.element)
      }, owner: Self.owner,
      copy: { element, name in
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return (error, nil) }
        return (error, (value as! AXUIElement))
      })
    return result.flatMap { window in
      guard let window else { return .success(nil) }
      guard let id = windowID(window, pid: Self.owner(window)),
        let focused = NativeTabRouting.focusedWindow(
          id, in: apps.values.lazy.map(\.routes), verifiedTarget: verifiedTarget)
      else { return .failure(.rejected) }
      return .success((focused, window))
    }
  }

  /// Reveals every window Ballast hid, taking over first any hide an earlier session left.
  /// A record is kept for a window that did not verifiably come back.
  private func revealAll() -> [String] {
    session.endComparison(.interrupted, desktop: desktop(), revealingAll: true)
    let kept = recovery.revealAll(
      live: isLive, now: ProcessInfo.processInfo.systemUptime, concealer: &concealer,
      screens: screens, client: axClient)
    session.overflowed = overflowed.filter { concealer.concealed[$0] != nil }
    save()
    return (kept + session.pendingComparisonReturns).map(displayLabel)
  }

  /// The desktop a Space transition drives from this thread. `slide` plays when the switch
  /// moves windows, toward `showing`; a scrolling `tiles` pass slides from `current`.
  private func desktop(
    slide: WindowSlide? = nil, showing: SpaceID? = nil, tiles: [WindowFrame] = [],
    current: [WindowID: CGRect] = [:]
  ) -> Desktop {
    Desktop(
      observer: self, client: axClient, screens: screens, carried: recovery,
      start: epoch.issued, slide: slide, showing: showing, tiles: tiles,
      current: current)
  }

  /// `SpaceDesktop` over Accessibility. It never reads or writes `session`: the transition
  /// calling it holds that.
  private struct Desktop: CompareDesktop {
    unowned let observer: WindowObserver
    let client: RoutedClient<AXFrameClient>
    let screens: [ScreenArea]
    let carried: Recovery
    /// The display epoch when the transition began; a change stops it before any move.
    var start: UInt64
    var selection: OverviewSelection?
    let slide: WindowSlide?
    let showing: SpaceID?
    let tiles: [WindowFrame]
    let current: [WindowID: CGRect]

    func key(_ window: WindowID) -> WindowKey? { observer.key(window) }
    var savedKeys: [WindowID: WindowKey] {
      get { observer.savedKeys }
      nonmutating set { observer.savedKeys = newValue }
    }
    func missingRecoveryKey(_ window: WindowID) {
      windowLog.error("Missing recovery key for \(self.observer.label(window), privacy: .public)")
    }
    func canRecordHide(_ window: WindowID) -> Bool { observer.canRecordHide(window) }
    func desktopPlacement(_ window: WindowID) -> Result<Bool, FrameError> {
      observer.desktopPlacement(window)
    }
    func isAppHidden(_ pid: Int32) -> Bool { observer.isAppHidden(pid) }
    var workingLayouts: WorkingLayouts? { observer.working }
    func destination(of window: WindowID) -> CGRect? { observer.applier.destination(window) }
    func persist(_ state: RecoveryState) -> Bool { observer.persist(state) }
    func willMove(
      hiding outgoing: [WindowID], showing incoming: [WindowID], from before: [WindowFrame],
      to after: [WindowFrame]
    ) -> Bool {
      observer.willMove(hiding: outgoing, showing: incoming, from: before, to: after, self)
    }
    func moveFailed() { observer.cancelSlide() }
    func learnComparisonMinimum(_ window: WindowID, size: CGSize) {
      observer.applier.raiseMinimum(for: window, to: size)
    }
    func setReservedSource(_ source: WindowFrame?) {
      // The independent comparison plate is ordered before any subsequent slide install.
      DispatchQueue.main.async { [slides = observer.slides] in slides.setReservedSource(source) }
    }

    var comparisonFocus: WindowID? {
      guard let (id, element) = try? observer.focusedElement().get(),
        observer.apps[id.pid] != nil
          || NSRunningApplication(processIdentifier: id.pid)?.activationPolicy == .regular
      else { return nil }
      let candidate = observer.windowCandidate(id, element)
      return WindowClassifier.isManageable(candidate, ownPID: observer.ownPID)
        && !observer.model.isAttached(id) ? id : nil
    }

    func isCurrent() -> Bool {
      guard let selection else { return !observer.stale(since: start) }
      return observer.isCurrent(selection) && !observer.stale(since: start)
    }

    func activate(_ window: WindowID) -> Bool {
      guard isCurrent() else { return false }
      return observer.raise(window, confirming: selection == nil ? nil : isCurrent)
    }

    func releaseFocus(from parked: [WindowID]) -> WindowID? {
      guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
        let candidate = parked.first(where: { $0.pid == pid })
      else { return nil }
      // AX can time out. Don't leave the parked app active, but respect a known later click.
      let focused = observer.focusedWindow() ?? candidate
      guard parked.contains(focused), isCurrent() else { return nil }
      return DispatchQueue.main.sync {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == focused.pid else {
          return nil
        }
        // Finder can itself own parked windows. Ballast never manages its own windows.
        return NSRunningApplication.current.activate() ? nil : focused
      }
    }

    func activate(_ window: WindowID, confirming current: @escaping () -> Bool) -> Bool {
      observer.raise(window, confirming: current)
    }
  }

  /// Installs the slide before the first AX write, unless the displays changed since the
  /// transition began.
  private func willMove(
    hiding outgoing: [WindowID], showing incoming: [WindowID], from before: [WindowFrame],
    to after: [WindowFrame], _ desktop: Desktop
  ) -> Bool {
    if let slide = desktop.slide {
      var before = before
      var after = after
      if !desktop.tiles.isEmpty {
        for tile in desktop.tiles where !incoming.contains(tile.window) {
          if let frame = desktop.current[tile.window] {
            before.append(WindowFrame(tile.window, frame))
          }
        }
        after = desktop.tiles
      }
      slides.install(
        slide, from: before, to: after,
        reservedTop: slide.screen.reserved(autoHide: config.barAutoHide).top,
        destination: desktop.showing, snapshots: config.windowSnapshots, target: actionTarget)
    }
    guard desktop.isCurrent() else {
      cancelSlide()
      return false
    }
    for id in outgoing { applier.cancelMotion(id) }
    return true
  }

  /// Writes the recovery state when it changed.
  @discardableResult
  private func save(publishing: Bool = false) -> Bool {
    guard timer != nil || paused else { return true }
    let written = checkpoint.save(session, to: desktop(), publishing: publishing)
    if written { restart.checkpoint(session, tracker: self) }
    return written
  }

  /// False when the state could not be written.
  private func persist(_ state: RecoveryState) -> Bool {
    guard timer != nil || paused else { return true }
    do {
      try checkpoint.persist(state) { try store.save(state) }
      return true
    } catch {
      windowLog.error("recovery state not saved: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  private func key(_ id: WindowID) -> WindowKey? {
    guard let app = apps[id.pid], let host = app.routes.recoveryTarget(of: id) else { return nil }
    return WindowKey(pid: id.pid, started: app.started, number: host.number)
  }

  /// A missing process and a failed sysctl both return nil.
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

  /// Only user-facing messages may include names and nicknames.
  private typealias WindowMessage = (_ label: (WindowID) -> String) -> String

  private func refuseWhileDisplaysChange() {
    InteractionTrace.current?.finish(.refused)
    report("Displays are changing: nothing moved")
  }

  private func report(_ text: String) { report { _ in text } }

  private func report(_ message: WindowMessage) {
    report(log: message(label), user: message(displayLabel))
  }

  private func report(_ message: (ReportAudience, (WindowID) -> String) -> String) {
    report(log: message(.log, label), user: message(.user, displayLabel))
  }

  private func report(log text: String, user: String) {
    windowLog.info("\(text, privacy: .public)")
    onReport(user)
    publish()
  }

  private static func describe(_ refusal: TransitionRefusal, label: (WindowID) -> String) -> String
  {
    switch refusal {
    case .settling: "displays are changing"
    case .noDisplay: "no display shows that Space"
    case .noScreens: "no screens to place windows on"
    case .notPrepared: "could not prepare the window switch"
    case .cancelled(let stranded):
      "session restoration was cancelled"
        + (stranded.isEmpty ? "" : "; not put back: " + stranded.map(label).joined(separator: ", "))
    case .incompleteHide(let stranded):
      "could not hide all required windows"
        + (stranded.isEmpty ? "" : "; not put back: " + stranded.map(label).joined(separator: ", "))
    case .notSaved(let stranded):
      "could not save recovery state"
        + (stranded.isEmpty ? "" : "; not put back: " + stranded.map(label).joined(separator: ", "))
    case .failed(let failure): describe(failure, label: label)
    }
  }

  private static func describe(_ failure: SwitchFailure, label: (WindowID) -> String) -> String {
    let reason =
      switch failure.error {
      case .frame(.unresponsive): "the app is not responding"
      case .frame(.rejected): "the window refused"
      case .noSafeSpot: "the window could not be moved off-screen"
      case .notRestored: "it did not come back on screen"
      case .unprepared: "it was un-minimized as the switch started"
      case .cancelled: "session restoration was cancelled"
      case .awaitingRecovery: "its previous move is still being checked"
      }
    let action =
      switch failure.step {
      case .conceal: "hide"
      case .reveal: "show"
      case .focus: "focus"
      }
    var text = "could not \(action) \(label(failure.window)), \(reason)"
    if !failure.stranded.isEmpty {
      text += "; not put back: " + failure.stranded.map(label).joined(separator: ", ")
    }
    return text
  }

  private func displayLabel(_ id: WindowID) -> String {
    let base = ReportAudience.user.window(id, app: apps[id.pid]?.info.name)
    guard let nickname = apps[id.pid]?.routes.name(of: id)?.nickname else { return base }
    return "\(nickname) — \(base)"
  }

  private func label(_ id: WindowID) -> String {
    ReportAudience.log.window(id)
  }

  /// The AX list may already have changed before its notification reaches this run loop.
  private func isLiveWindow(_ id: WindowID) -> Bool {
    guard AXIsProcessTrusted(), !hiddenByEarlierSession(id), let app = apps[id.pid],
      let host = verifiedTarget(id), let element = app.windows[host],
      app.info.running?.isTerminated != true, windowID(element, pid: id.pid) == host,
      let windows: [AXUIElement] = attribute(app.element, kAXWindowsAttribute)
    else { return false }
    return windows.contains(element)
      || (app.discovery.remembers(element, as: host) && Self.onScreen(host))
  }

  private func isCurrent(_ selection: OverviewSelection) -> Bool {
    guard isLiveWindow(selection.id) else { return false }
    let focused = focusedElement()
    if case .success(let (window, live)?) = focused,
      let tracked = actionElement(window), !CFEqual(tracked, live)
    {
      return false
    }
    return selection.isCurrent(
      tracker: self, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
      focused: focused.map { $0?.0 })
  }

  /// Raises `id`, makes it its app's main window and activates the app, so a window of an app
  /// that is already frontmost (one with windows on two displays) still takes focus. Only an
  /// explicit focus, Space switch or focus restore calls this; tile passes use `restack`.
  @discardableResult
  private func raise(_ id: WindowID, confirming current: (() -> Bool)? = nil) -> Bool {
    guard !isImmersive(id), let app = apps[id.pid], let host = verifiedTarget(id),
      let element = app.windows[host]
    else { return false }
    return raise(host: host, element: element, application: app.element, confirming: current)
  }

  private func raise(
    host: WindowID, element: AXUIElement, application: AXUIElement,
    confirming current: (() -> Bool)?
  ) -> Bool {
    func accepted(_ request: () -> AXError) -> Bool {
      let result = gate.ask(host.pid, category: .action) { () -> Result<Void, FrameError> in
        let error = request()
        return error == .success ? .success(()) : .failure(FrameError(error))
      }
      if case .success = result { return true }
      return false
    }
    if let current, !current() { return false }
    // A raise leaves the focus ring at its old depth; activation can reorder too, so tell it last.
    defer { onRaise(host) }
    let raised = accepted { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
    if let current, !raised || !current() { return false }
    let main = accepted {
      AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
    // A slow owner may have held the worker while the user switched applications.
    if let current, !main || !current() { return false }
    let front = accepted {
      AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    guard current != nil else { return front && (raised || main) }
    guard front, let focused: AXUIElement = attribute(application, kAXFocusedWindowAttribute)
    else { return false }
    return CFEqual(focused, element)
  }

  /// Brings each Space's front window forward on its display without activating its app,
  /// skipping the focused app's windows (`Arrangement.restack`).
  private func restack(_ raised: [WindowID]) {
    guard !raised.isEmpty, case .success(let focused) = focusedElement() else { return }
    for id in Arrangement.restack(raised, focused: focused?.0, model: model) {
      guard !isImmersive(id), let host = verifiedTarget(id),
        let element = apps[id.pid]?.windows[host]
      else {
        continue
      }
      // Resolving a tab or raising the previous display's window can block on its owner.
      guard case .success(let current) = focusedElement(), current?.0 == focused?.0, !settling
      else { return }
      gate.send(Self.owner(element), category: .action) {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
      }
    }
  }

  private func actionTarget(_ id: WindowID) -> WindowID? {
    apps[id.pid]?.routes.name(of: id)?.target
  }

  private func verifiedTarget(_ id: WindowID) -> WindowID? {
    guard let app = apps[id.pid] else { return nil }
    return app.routes.target(of: id) { host, bar in
      guard let element = app.windows[host] else { return false }
      if let owner: CFTypeRef = attribute(bar, kAXWindowAttribute) {
        return CFEqual(owner, element)
      }
      // Closing the other tabs can destroy the bar. A failed owner read alone proves nothing.
      guard let listed: [AXUIElement] = attribute(app.element, kAXWindowsAttribute),
        listed.contains(element),
        let controls: [AXUIElement] = attribute(element, kAXChildrenAttribute)
      else { return false }
      return controls.allSatisfy { control in
        guard let role: String = attribute(control, kAXRoleAttribute) else { return false }
        return role != kAXTabGroupRole
      }
    }
  }

  private func actionElement(_ id: WindowID) -> AXUIElement? {
    actionTarget(id).flatMap { apps[$0.pid]?.windows[$0] }
  }

  private func liveFrame(_ id: WindowID) -> CGRect? {
    actionTarget(id).flatMap { WindowGeometry.frame(of: $0.number) }
  }

  func name(of window: WindowID) -> WindowName? { apps[window.pid]?.routes.name(of: window) }

  func isPresent(_ id: WindowID) -> Bool { actionElement(id) != nil }

  /// Minimized and fullscreen windows and hidden apps keep their state.
  private func isTileable(_ id: WindowID, reads: TickOwnerReads? = nil) -> Bool {
    guard let element = actionElement(id) else { return false }
    let minimized: Bool? = attribute(element, kAXMinimizedAttribute)
    return minimized != true && isConcealable(id, reads: reads)
  }

  /// Windows Ballast may hide: present, named across sessions so the hide can be recovered,
  /// not fullscreen (macOS gives those their own Space), app not hidden by the user.
  /// Minimized ones are passed on; the concealer leaves them alone.
  private func isConcealable(_ id: WindowID, reads: TickOwnerReads? = nil) -> Bool {
    canRecordHide(id) && desktopPlacement(id, reads: reads) == .success(true)
  }

  private func canRecordHide(_ id: WindowID) -> Bool {
    key(id) != nil && !hiddenByEarlierSession(id)
  }

  private func desktopPlacement(_ id: WindowID, reads: TickOwnerReads? = nil) -> Result<
    Bool, FrameError
  > {
    guard !isImmersive(id), !isAppHidden(id.pid, reads: reads) else { return .success(false) }
    return gate.allowsDesktopPlacement(actionElement(id), owner: Self.owner) { element, value in
      AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value)
    }
  }

  private func isAppHidden(_ pid: pid_t, reads: TickOwnerReads? = nil) -> Bool {
    guard let app = apps[pid] else { return false }
    if app.info.running?.isHidden == true { return true }
    func hidden() -> Bool? { attribute(app.element, kAXHiddenAttribute) }
    return reads?.isHidden(pid, read: hidden) ?? (hidden() == true)
  }

  private static func readFrame(_ element: AXUIElement, gate: OwnerGate) -> Result<
    CGRect, FrameError
  > {
    gate.readFrame(
      owner(element),
      copy: { names, options, value in
        gate.message(to: element) {
          AXUIElementCopyMultipleAttributeValues(element, names, options, &value)
        }
      },
      attribute: { name, value in
        gate.message(to: element) {
          AXUIElementCopyAttributeValue(element, name as CFString, &value)
        }
      })
  }

  private func checkComparisonPanes(_ window: WindowID? = nil) {
    guard !settling, session.comparison.id != nil else { return }
    let desk = desktop()
    let previous = session.comparison
    session.checkComparisonPanes(window, desktop: desk)
    finishComparison(previous, desktop: desk, syncFocus: false)
    if session.comparison.id == nil { publish() }
  }

  /// A creation or AX notification can arrive late, or a background app can change its
  /// own focused window. Only the actual foreground standard window ends Compare.
  private func checkComparisonFocus() {
    guard !settling, session.comparison.id != nil else { return }
    let desk = desktop()
    let previous = session.comparison
    session.endComparisonIfFocusMoved(desktop: desk)
    finishComparison(previous, desktop: desk)
  }

  private func finishComparison(
    _ previous: CompareSession, desktop: Desktop, syncFocus: Bool = true
  ) {
    guard session.comparison.needsPlacement(after: previous, desktop: desktop) else { return }
    if syncFocus, let id = desktop.comparisonFocus, !previous.contains(id) { focus(id) }
    applyPlacement()
  }

  private func resolveFocus() {
    updates.resolveFocus(
      known: knownFocus, focus: focus, discover: discoverFocus, refresh: refreshOutline)
  }

  private func knownFocus(_ pid: pid_t) -> (WindowID, AXUIElement)? {
    guard !settling, drag == nil, session.comparison.id == nil,
      let app = apps[pid], app.info.running?.isActive == true, app.complete,
      app.pendingTargets.isEmpty, gate.isAvailable(pid),
      let (id, element) = try? focusedElement().get(), id.pid == pid, Self.owner(element) == pid,
      app.windows[id] == element, session.isPlainFocus(id), !hiddenByEarlierSession(id),
      !apps.values.contains(where: { other in
        other !== app && other.windows[WindowID(pid: other.info.pid, number: id.number)] != nil
      }),
      app.discovery.unchangedStandalone(
        id, element: element, routes: app.routes,
        children: { self.attribute(element, kAXChildrenAttribute) }),
      !settling
    else { return nil }
    return (id, element)
  }

  private func discoverFocus(_ owners: [pid_t]) {
    guard owners.contains(where: { apps[$0] != nil }) else { return }
    let alive = Self.aliveWindows()
    for pid in owners {
      if let app = apps[pid] { reconcile(app, alive: alive, forFocus: true) }
    }
    if session.comparison.id != nil { return checkComparisonFocus() }
    guard !settling, let (id, window) = try? focusedElement().get(), owners.contains(id.pid),
      let app = apps[id.pid],
      currentTile(window, in: app, acceptsAttached: { _ in true })?.id == id
    else { return }
    focus(id)
  }

  private func focus(_ id: WindowID) {
    if session.isComparing(id) || isImmersive(id) { return }
    let space = model.spaceID(containing: id)
    let before = space.flatMap(model.space)?.lastFocus
    let rollback = ActionRollback(model: model, setup: setup)
    let from = model.space(model.focusedSpace)
    let slide = space.flatMap { isShown($0) ? nil : self.slide(to: $0, from: setup.visible) }
    let desktop = desktop(slide: slide, showing: space)
    let outcome = session.focus(id, desktop: desktop)
    if outcome != .ignored {
      windowLog.info("focused window \(id.number)")
    }
    switch outcome {
    case .ignored: return
    case .layout:
      focusLayout(id, rollback: rollback, focus: .observed)
    case .switched(let result):
      finishSwitch(
        result, to: space.flatMap(model.space), from: from, selecting: space.map { [$0] } ?? [],
        since: rollback.visible)
    case .focused where model.isAttached(id):
      // A hidden attached window of a shown Space comes back when the user focuses it.
      if concealer.concealed[id] != nil {
        _ = showShownSpaces(failure: "Kept windows where they were")
      }
      publish()
    case .focused where before != id || overflowed.contains(id) || concealer.concealed[id] != nil:
      focusLayout(id, rollback: rollback, focus: .observed)
    case .focused: publish()
    }
  }

  /// Standard windows before applying ignore rules, or nil if the app did not answer. Within
  /// `gate.complete`, a window left out because its role read timed out voids the listing.
  private func standardWindows(_ app: App) -> [(WindowID, AXUIElement)]? {
    var discovery = WindowDiscovery<AXUIElement>()
    let windows = standardWindows(app, discovery: &discovery, direct: nil, isPoll: false)
    return discovery.listing == .failed ? nil : windows
  }

  private func standardWindows(
    _ app: App, discovery: inout WindowDiscovery<AXUIElement>, direct: AXUIElement?, isPoll: Bool
  ) -> [(WindowID, AXUIElement)]? {
    let (result, elements): (AXError, [AXUIElement]?) = gate.windowList(app.info.pid) { value in
      gate.message(to: app.element) {
        AXUIElementCopyAttributeValue(app.element, kAXWindowsAttribute as CFString, &value)
      }
    }
    if elements == nil {
      windowLog.info("pid \(app.info.pid): AXWindows failed (AXError \(result.rawValue))")
    }
    guard result != .cannotComplete else { return nil }
    let windows = discovery.windows(
      listed: elements, direct: direct, ownPID: ownPID, isPoll: isPoll,
      known: app.windows,
      standalone: { host in
        guard let tile = app.routes.tile(for: host) else { return false }
        return !app.routes.isGrouped(tile)
      },
      identify: { element in
        let id = self.windowID(element, pid: app.info.pid)
        if id == nil, element == direct {
          windowLog.info("Window discovery deferred: no window number")
        }
        return id
      },
      candidate: { id, element in
        let candidate = self.windowCandidate(id, element)
        let decision = WindowClassifier.classify(candidate, ownPID: self.ownPID)
        if decision == .unresolved { app.complete = false }
        if element == direct {
          switch decision {
          case .standard, .floating: break
          case .attached:
            windowLog.info("\(self.label(id), privacy: .public): attached to its Space")
          case .unresolved:
            windowLog.info("\(self.label(id), privacy: .public): awaiting AX role or subrole")
          case .excluded:
            let reason =
              switch candidate.subrole {
              case "AXSystemDialog": "system dialog"
              case "AXSystemFloatingWindow": "system floating panel"
              default: "nonstandard AX role or subrole"
              }
            windowLog.info(
              "\(self.label(id), privacy: .public): excluded: \(reason, privacy: .public)")
          }
        }
        return candidate
      },
      confirmed: { id, element in
        // Only the exact standalone element Ballast parked can bypass on-screen confirmation.
        if app.windows[id] == element, app.routes.isParkedStandalone(id, in: self.concealer) {
          return true
        }
        guard Self.onScreen(id) else {
          windowLog.debug("\(self.label(id), privacy: .public): not confirmed on screen")
          return false
        }
        if app.windows[id] != element {
          windowLog.info("\(self.label(id), privacy: .public): discovered outside AXWindows")
        }
        return true
      })
    if discovery.listing != .complete { app.complete = false }
    return windows
  }

  /// The app's last focused window can be a background tab or on another macOS Space.
  private static func onScreen(_ id: WindowID) -> Bool {
    let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id.number))
    guard let entry = (info as? [[String: Any]])?.first else { return false }
    return entry[kCGWindowOwnerPID as String] as? Int32 == id.pid
      && entry[kCGWindowIsOnscreen as String] as? Bool == true
  }

  private func orderedOut(_ host: WindowID, in app: App) -> Bool {
    let key = WindowKey(pid: host.pid, started: app.started, number: host.number)
    guard !app.routes.isParkedStandalone(host, in: concealer), !recovery.hasPendingHide(key),
      app.info.running?.isHidden == false, WindowGeometry.isOrderedOut(host.number),
      let element = app.windows[host]
    else { return false }
    let minimized: Result<Bool?, FrameError> = read(element, kAXMinimizedAttribute)
    guard case .success(let value) = minimized, value != true else { return false }
    let fullscreen: Result<Bool?, FrameError> = read(element, "AXFullScreen")
    guard case .success(let value) = fullscreen else { return false }
    return value != true
  }

  private func hiddenByEarlierSession(_ id: WindowID) -> Bool {
    guard let started = apps[id.pid]?.started else { return false }
    let host = apps[id.pid]?.routes.recoveryTarget(of: id) ?? id
    return recovery.hasPendingHide(WindowKey(pid: host.pid, started: started, number: host.number))
  }

  private func windowCandidate(_ id: WindowID, _ element: AXUIElement) -> WindowCandidate {
    gate.windowCandidate(
      id,
      copy: { names, options, value in
        gate.message(to: element) {
          AXUIElementCopyMultipleAttributeValues(element, names, options, &value)
        }
      },
      attribute: { self.attribute(element, $0) })
  }

  private func windowID(_ element: AXUIElement, pid: pid_t) -> WindowID? {
    func setTimeout(_ seconds: Float) -> AXError {
      guard pid > 0, Self.owner(element) == pid else { return .invalidUIElement }
      return AXUIElementSetMessagingTimeout(element, seconds)
    }
    return gate.withTimeout(set: setTimeout) {
      systemIdentity.number(of: element, owner: pid, gate: gate).map {
        WindowID(pid: pid, number: $0)
      }
    }
  }

  /// The process that answers for `element`; a local lookup, no request.
  private static func owner(_ element: AXUIElement) -> pid_t {
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    return pid
  }

  /// Frames, hiding and recovery through the gate.
  private var axClient: RoutedClient<AXFrameClient> {
    RoutedClient(
      AXFrameClient(apps: apps, gate: gate, epoch: epoch, observer: self), target: verifiedTarget)
  }

  private func axClient(reads: TickOwnerReads) -> RoutedClient<AXFrameClient> {
    RoutedClient(AXFrameClient(apps: apps, gate: gate, epoch: epoch, observer: self, reads: reads))
    {
      id in
      let target = self.verifiedTarget(id)
      if target == nil { reads.forget(id.pid) }
      return target
    }
  }

  private func gatedFrame(_ element: AXUIElement) -> Result<CGRect, FrameError> {
    Self.readFrame(element, gate: gate)
  }

  private func read<T>(_ element: AXUIElement, _ name: String) -> Result<T?, FrameError> {
    gate.readAttribute(Self.owner(element)) { value in
      gate.message(to: element) {
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
      }
    }.map { $0 as? T }
  }

  /// An attribute's value, `nil` on any failure; callers that must tell a timeout use `read`.
  private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    try? read(element, name).get()
  }

  private func logWindow(_ app: App, _ element: AXUIElement, _ event: String) {
    let number = windowID(element, pid: app.info.pid)?.number ?? 0
    windowLog.info("pid \(app.info.pid): \(event, privacy: .public) \(number)")
  }

  /// Every window the window server has, on any macOS Space, minimized or not; `nil` when the
  /// list could not be read. Numbers, owners and visibility need no Screen Recording access.
  static func aliveWindows(onScreen: ((WindowID) -> Void)? = nil) -> Set<WindowID>? {
    guard let info = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    return Set(
      info.compactMap { entry in
        guard let pid = entry[kCGWindowOwnerPID as String] as? Int32,
          let number = entry[kCGWindowNumber as String] as? Int
        else { return nil }
        let id = WindowID(pid: pid, number: number)
        if let onScreen, entry[kCGWindowIsOnscreen as String] as? Bool == true { onScreen(id) }
        return id
      })
  }

  /// Establish a baseline on opening, then reuse the poll's existing WindowServer listing.
  private func pickerWindows() -> Set<WindowID>? {
    var visible: Set<WindowID> = []
    let alive = Self.aliveWindows { visible.insert($0) }
    if alive != nil { pickerCache.observeVisibility(visible) }
    return alive
  }

  private func publish() {
    guard !paused else { return }
    save(publishing: true)
    updates.request()
  }

  private func pickerRefusals(_ windows: [WindowSummary]) -> [WindowID: CompareRefusal] {
    guard case .picking(let left, _) = session.comparison.phase else {
      pickerCache = ComparePickerCache()
      pickerCooling = []
      return [:]
    }
    // A timed-out probe must not keep a recovered app disabled.
    if pickerCooling.contains(where: gate.isAvailable) { pickerCache.invalidate() }
    let refused = pickerCache.refusals(
      for: windows, in: session, originalFrame: liveFrame(left.window), desktop: desktop(),
      config: config, minimums: applier.learnedMinimums, isFixed: isFixed)
    pickerCooling = gate.cooling
    return refused
  }

  private func snapshot() -> ObserverState {
    summaries.update(
      session, screens: screens, config: config, working: working,
      minimums: applier.learnedMinimums,
      identity: { id in
        let app = apps[id.pid]
        return (
          app?.info.name ?? "pid \(id.pid)", app?.routes.title(of: id) ?? "",
          app?.routes.name(of: id), isPresent(id)
        )
      }, hidden: { apps[$0]?.info.running?.isHidden == true })
    return ObserverState(
      windows: summaries.windows.filter { !isImmersive($0.id) }, spaces: summaries.spaces,
      placement: setup.current?.placement,
      moves: setup.moves, working: working,
      comparison: session.comparison.id == nil ? nil : session.comparison,
      comparisonRefusals: pickerRefusals(summaries.windows),
      trouble: TroubleState(
        cooling: gate.cooling, concealer: concealer,
        pending: recovery.pending(live: isLive) + session.pendingComparisonReturns,
        stranded: session.stranded(desktop: desktop()),
        runningName: { NSRunningApplication(processIdentifier: $0)?.localizedName },
        name: { apps[$0]?.info.name }))
  }

  /// Non-timeout write refusals show up in the frame readback.
  private struct AXFrameClient: ConcealClient {
    let apps: [pid_t: App]
    let gate: OwnerGate
    let epoch: DisplayEpoch
    weak var observer: WindowObserver?
    /// Shared owner reads for one tick; without it every write asks its owner afresh.
    var reads: TickOwnerReads?

    func isAvailable(_ pid: Int32) -> Bool { gate.isAvailable(pid) }

    func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
      guard let element = apps[window.pid]?.windows[window] else { return .failure(.rejected) }
      return gate.readAttribute(window.pid) {
        AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &$0)
      }.flatMap { value in
        guard let minimized = value as? Bool else { return .failure(.rejected) }
        return .success(minimized)
      }
    }

    func frame(of window: WindowID) -> Result<CGRect, FrameError> {
      guard let element = apps[window.pid]?.windows[window] else {
        reads?.forget(window.pid)
        return .failure(.rejected)
      }
      let result = WindowObserver.readFrame(element, gate: gate)
      if case .failure = result { reads?.forget(window.pid) }
      return result
    }

    func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<
      Void, FrameError
    > {
      guard let app = apps[window.pid], let element = app.windows[window] else {
        return .failure(.rejected)
      }
      guard target != current else { return .success(()) }
      // AX creation and resize callbacks can beat the main-thread WindowServer snapshot.
      if let observer,
        observer.isImmersive(window)
          || (app.info.running?.isActive == true
            && observer.screens.contains { $0.frame == current })
      {
        return .failure(.rejected)
      }
      // Enhanced UI (set for assistive tech by Chrome and Electron apps) animates and
      // reverts programmatic frames; switch it off for the write only.
      let enhancedUI = "AXEnhancedUserInterface" as CFString
      return gate.writeWindowFrame(
        window.pid, target: target, current: current, epoch: epoch, reads: reads,
        readEnhanced: {
          gate.readAttribute(window.pid) {
            AXUIElementCopyAttributeValue(app.element, enhancedUI, &$0)
          }.map { $0 as? Bool }
        },
        setEnhanced: {
          AXUIElementSetAttributeValue(
            app.element, enhancedUI, $0 ? kCFBooleanTrue : kCFBooleanFalse)
        },
        set: { AXUIElementSetAttributeValue(element, $0 as CFString, $1) })
    }
  }
}

extension OwnerGate {
  fileprivate func message(to element: AXUIElement, _ request: () -> AXError) -> AXError {
    withTimeout(set: { AXUIElementSetMessagingTimeout(element, $0) }, request) ?? .failure
  }

  /// A listing gap leaves the recovery owner intact but proves nothing about placement.
  func allowsDesktopPlacement<Element>(
    _ target: Element?, owner: (Element) -> pid_t,
    readFullscreen: (Element, inout CFTypeRef?) -> AXError
  ) -> Result<Bool, FrameError> {
    guard let target else { return .failure(.rejected) }
    return readAttribute(owner(target)) { readFullscreen(target, &$0) }.flatMap { value in
      guard let value else { return .success(true) }
      guard let fullscreen = value as? Bool else { return .failure(.rejected) }
      return .success(!fullscreen)
    }
  }

  /// One attribute through the gate. A `nil` value: the element has no such attribute or
  /// value. Rejected: the element is gone or refused. Unresponsive: its owner timed out now or
  /// is cooling down.
  fileprivate func readAttribute(
    _ pid: pid_t, _ copy: (inout CFTypeRef?) -> AXError
  ) -> Result<CFTypeRef?, FrameError> {
    var value: CFTypeRef?
    switch askAX(pid, { copy(&value) }) {
    case .success: return .success(value)
    case .attributeUnsupported, .noValue: return .success(nil)
    case let error: return .failure(FrameError(error))
    }
  }
}

private func axCallback(
  _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
  _ refcon: UnsafeMutableRawPointer?
) {
  guard let refcon else { return }
  let observer = Unmanaged<WindowObserver>.fromOpaque(refcon).takeUnretainedValue()
  let name = notification as String
  let phase: InteractionTrace.Phase
  switch name {
  case kAXFocusedWindowChangedNotification: phase = .focus
  case kAXMovedNotification, kAXResizedNotification:
    phase = observer.trackingDrag ? .drag : .notification
  default: phase = .notification
  }
  InteractionTrace.interval(phase) { observer.handle(element, name) }
}
