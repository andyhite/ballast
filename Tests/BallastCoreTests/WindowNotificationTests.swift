import ApplicationServices
import BallastCore
import Testing

private let id = WindowID(pid: 10, number: 41)
private typealias Tile = WindowEvent.Tile

private func route(_ name: String, paused: Bool = false) -> WindowNotification {
  WindowNotification(name, paused: paused)
}

@Suite struct WindowNotificationTests {
  @Test func applicationRoutes() {
    for name in [kAXApplicationHiddenNotification, kAXApplicationShownNotification] {
      #expect(
        route(name) == .application([.logApp, .reconcile, .visibilityChanged, .refreshOutline]))
    }
    #expect(
      route(kAXFocusedWindowChangedNotification)
        == .application([.reconcile, .focus, .refreshOutline]))
    #expect(route("AXSomethingNew") == .application([.logWindow]))
  }

  @Test func windowRoutes() {
    #expect(route(kAXWindowMiniaturizedNotification) == .window(.minimize))
    #expect(route(kAXWindowDeminiaturizedNotification) == .window(.minimize))
    #expect(route(kAXTitleChangedNotification) == .window(.title))
    #expect(route(kAXMovedNotification) == .window(.move))
    #expect(route(kAXResizedNotification) == .window(.resize))
  }

  @Test func desktopRoutes() {
    #expect(route("AXExposeShowDesktop") == .desktop(.enter))
    #expect(route("AXExposeExit") == .desktop(.exit))
  }

  @Test func pausedIgnoresEverythingIncludingDesktop() {
    let names = [
      kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
      kAXApplicationHiddenNotification, kAXFocusedWindowChangedNotification,
      kAXApplicationShownNotification, kAXWindowMiniaturizedNotification,
      kAXWindowDeminiaturizedNotification, kAXMovedNotification, kAXResizedNotification,
      kAXTitleChangedNotification,
      "AXExposeShowDesktop", "AXExposeExit", "AXSomethingNew",
    ]
    for name in names { #expect(route(name, paused: true) == .ignore, "\(name)") }
  }

  @Test func duplicateCreationStillSuppliesDirectEvidence() {
    let created = WindowNotification.application([.logApp, .reconcileCreated, .refreshOutline])
    let names = [kAXWindowCreatedNotification, kAXWindowCreatedNotification]
    #expect(names.map { route($0) } == [created, created])
  }

  @Test func destroyedBeforeCreatedStillReconciles() {
    let names = [kAXUIElementDestroyedNotification, kAXWindowCreatedNotification]
    #expect(
      names.map { route($0) } == [
        .application([.logApp, .invalidateBars, .reconcile, .refreshOutline]),
        .application([.logApp, .reconcileCreated, .refreshOutline]),
      ])
  }

  @Test func lateMoveAfterDestructionCannotStartADrag() {
    let move = WindowEvent.move
    #expect(move.action(for: Tile(id), buttonDown: true) == .readFrame(id, tryLiveDrag: false))
    #expect(
      route(kAXUIElementDestroyedNotification)
        == .application([.logApp, .invalidateBars, .reconcile, .refreshOutline]))
    // Reconciliation removed the tile before the queued move arrived.
    #expect(move.action(for: nil, buttonDown: true) == .ignore)
  }

  @Test func unknownElement() {
    for event in [WindowEvent.move, .resize, .title] {
      #expect(event.action(for: nil, buttonDown: true) == .ignore)
    }
  }

  @Test func minimizeReportsEvenWhenUnknown() {
    #expect(WindowEvent.minimize.action(for: nil, buttonDown: false) == .minimize(nil))
    #expect(WindowEvent.minimize.action(for: Tile(id), buttonDown: false) == .minimize(id))
  }

  @Test func titleReadsOnlyKnownWindows() {
    #expect(WindowEvent.title.action(for: Tile(id), buttonDown: false) == .readTitle(id))
  }

  @Test func attachedWindows() {
    let attached = Tile(id, attached: true)
    #expect(WindowEvent.move.action(for: attached, buttonDown: true) == .watchMove(id))
    #expect(WindowEvent.move.action(for: attached, buttonDown: false) == .reattach(id))
    #expect(WindowEvent.resize.action(for: attached, buttonDown: true) == .ignore)
    #expect(WindowEvent.resize.action(for: attached, buttonDown: false) == .ignore)
  }

  @Test func comparingWindows() {
    let bare = Tile(id, comparing: true)
    let outlined = Tile(id, comparing: true, outlined: true)
    for event in [WindowEvent.move, .resize] {
      #expect(
        event.action(for: bare, buttonDown: false) == .checkComparison(id, refreshOutline: false))
      #expect(
        event.action(for: outlined, buttonDown: true) == .checkComparison(id, refreshOutline: true))
    }
  }

  @Test func regularWindowsReadFrameWithDragFlag() {
    for event in [WindowEvent.move, .resize] {
      #expect(event.action(for: Tile(id), buttonDown: false) == .readFrame(id, tryLiveDrag: false))
      #expect(
        event.action(for: Tile(id, dragging: true), buttonDown: true)
          == .readFrame(id, tryLiveDrag: true))
    }
  }

  @Test func acceptsAttached() {
    #expect(WindowEvent.move.acceptsAttached(watchingTitle: false))
    #expect(WindowEvent.resize.acceptsAttached(watchingTitle: false))
    #expect(!WindowEvent.title.acceptsAttached(watchingTitle: false))
    #expect(WindowEvent.title.acceptsAttached(watchingTitle: true))
    #expect(!WindowEvent.minimize.acceptsAttached(watchingTitle: true))
  }

  @Test func geometry() {
    #expect(WindowEvent.move.isGeometry)
    #expect(WindowEvent.resize.isGeometry)
    #expect(!WindowEvent.title.isGeometry)
    #expect(!WindowEvent.minimize.isGeometry)
  }

  @Test func floatReturnChecksOnlyExplicitFalseResize() {
    #expect(WindowEvent.resize.checksFloatReturn(fullscreen: false))
    #expect(!WindowEvent.resize.checksFloatReturn(fullscreen: true))
    #expect(!WindowEvent.resize.checksFloatReturn(fullscreen: nil))
    for event in [WindowEvent.move, .title, .minimize] {
      #expect(!event.checksFloatReturn(fullscreen: false))
    }
  }

  @Test func settlingOrConcealedSkipsFrameRecording() {
    #expect(WindowEvent.recordsFrame(settling: false, concealed: false))
    #expect(!WindowEvent.recordsFrame(settling: true, concealed: false))
    #expect(!WindowEvent.recordsFrame(settling: false, concealed: true))
    #expect(!WindowEvent.recordsFrame(settling: true, concealed: true))
  }

  @Test func frameFeedbackFollowsTheDragBeforeTheOutline() {
    #expect(WindowEvent.feedback(dragging: true, outlined: true) == .updateDrag)
    #expect(WindowEvent.feedback(dragging: false, outlined: true) == .refreshOutline)
    #expect(WindowEvent.feedback(dragging: false, outlined: false) == .ignore)
  }
}
