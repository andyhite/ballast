import AppKit
import SwiftUI
import Testing

@testable import Ballast
@testable import BallastCore

private let a = WindowID(pid: 10, number: 1)
private let b = WindowID(pid: 10, number: 2)
private let c = WindowID(pid: 10, number: 3)
private let x = WindowID(pid: 20, number: 1)

@MainActor
private struct Bar {
  var state: ObserverState
  let near, far: SpaceID
  let icons: [WindowID: CGRect]

  init(grouped: Bool, layout: LayoutName = .stack, minimized: WindowID? = nil) {
    _ = NSApplication.shared
    var model = SpaceModel(names: ["Near", "Far"])
    (near, far) = (model.spaceOrder[0], model.spaceOrder[1])
    for id in [a, b, c] { model.adopt(id, into: near) }
    model.adopt(x, into: far)
    if grouped { model.group(b, with: a) }
    let near = near
    state = ObserverState(
      windows: model.spaces.flatMap { space in
        space.windows.map {
          WindowSummary(
            id: $0, app: "Terminal", title: "Build", space: space.id, active: $0 == b,
            concealed: grouped && $0 == a, inLayout: $0 != minimized,
            stack: space.stackGroup(containing: $0))
        }
      },
      spaces: model.spaces.map {
        SpaceSummary(
          id: $0.id, name: $0.name, screen: 1, shown: $0.id == near, focused: $0.id == near,
          layout: layout)
      })
    icons = [
      a: CGRect(x: 0, y: 3, width: 32, height: 28), b: CGRect(x: 32, y: 3, width: 32, height: 28),
      c: CGRect(x: 64, y: 3, width: 32, height: 28), x: CGRect(x: 96, y: 3, width: 32, height: 28),
    ]
  }

  func drag(_ window: WindowID, option: Bool) -> BarDrag {
    BarDrag(
      window: state.windows.first { $0.id == window }!, state: state,
      buttons: [far: CGRect(x: 300, y: 3, width: 60, height: 28)],
      bar: CGRect(x: 0, y: 720, width: 400, height: ScreenArea.barHeight),
      visible: CGRect(x: 0, y: 0, width: 400, height: 760), scale: 2, ordersPanels: false,
      grouping: option, icons: icons, dwell: .zero, load: { _ in nil })
  }

  func render(width: CGFloat, name: String, preview: Bool = false) throws -> Data {
    let presentation = BarPresentation(config: .defaults)
    if preview {
      presentation.drag = drag(c, option: true)
      presentation.drag?.move(to: CGPoint(x: 40, y: 14))
    }
    let bar = WindowBar(
      windows: state.windows.filter { $0.space == near }, presentation: presentation,
      state: state, perform: { _ in }, buttons: { [:] }, miniature: { _ in nil },
      rename: { _ in }, clear: { _ in }
    )
    .frame(width: width, height: 28)
    .menuStyle(.borderlessButton)
    .controlSize(.small)
    .font(.system(size: 12, weight: .medium))
    .padding(4)
    .background(Color(nsColor: .windowBackgroundColor))
    let host = NSHostingView(rootView: bar)
    host.frame = CGRect(x: 0, y: 0, width: width + 8, height: 36)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    #expect(!window.isVisible)
    let png = try #require(rep.representation(using: .png, properties: [:]))
    if let dir = ProcessInfo.processInfo.environment["BALLAST_RENDER_DIR"] {
      let directory = URL(fileURLWithPath: dir)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try png.write(to: directory.appendingPathComponent("\(name).png"))
    }
    return png
  }
}

@Suite @MainActor struct WindowBarTests {
  @Test func optionDragFramesOnlyEligibleIconsAndGroupsOnRelease() {
    let bar = Bar(grouped: false)
    let drag = bar.drag(c, option: true)
    #expect(drag.eligible.contains(a) && drag.eligible.contains(b))
    #expect(!drag.eligible.contains(c) && !drag.eligible.contains(x))
    drag.move(to: CGPoint(x: 40, y: 14))
    #expect(drag.groupTarget == b)
    drag.move(to: CGPoint(x: 110, y: 14))
    #expect(drag.groupTarget == nil)
    drag.move(to: CGPoint(x: 10, y: 14))
    #expect(
      drag.release(at: CGPoint(x: 10, y: 14), center: nil, centers: []) == .groupWindow(c, with: a))
    #expect(drag.groupTarget == nil && drag.cancelled)
  }

  @Test func invalidOptionReleaseNeverFallsBackToAnOrdinaryDrop() {
    let bar = Bar(grouped: false)
    for point in [CGPoint(x: 110, y: 14), CGPoint(x: 330, y: 14), CGPoint(x: 80, y: 14)] {
      let drag = bar.drag(c, option: true)
      drag.move(to: point)
      #expect(drag.release(at: point, center: 80, centers: [16, 48, 80]) == nil)
    }
    // Leaving a hovered target before release leaves nothing to group.
    let drag = bar.drag(c, option: true)
    drag.move(to: CGPoint(x: 10, y: 14))
    #expect(drag.release(at: CGPoint(x: 200, y: 14), center: nil, centers: []) == nil)
  }

  @Test func keyboardMenuAndDragChooseTheSameDuplicateByIdentity() throws {
    let bar = Bar(grouped: false)
    let source = try #require(bar.state.windows.first { $0.id == c })
    var chosen: WindowAction?
    let menu = try #require(
      Controller.groupMenu(for: source, state: bar.state) { chosen = $0 })
    #expect(menu.items.map(\.title) == ["Terminal — Build (1)", "Terminal — Build (2)"])
    menu.performActionForItem(at: 1)
    let drag = bar.drag(c, option: true)
    let point = CGPoint(x: 40, y: 14)
    drag.move(to: point)
    #expect(chosen == .groupWindow(c, with: b))
    #expect(drag.release(at: point, center: nil, centers: []) == chosen)
    let first = try #require(bar.state.windows.first)
    #expect(
      bar.state.groupTargets(for: first).map(\.label) == [
        "Terminal — Build (2)", "Terminal — Build (3)",
      ])
  }

  @Test func excludesSiblingsFloatsUnavailableAndSuspendedGroups() throws {
    let bar = Bar(grouped: true)
    let source = try #require(bar.state.windows.first { $0.id == a })
    #expect(bar.drag(a, option: true).eligible == [c])
    let floating = Bar(grouped: true, layout: .floating)
    #expect(floating.drag(a, option: true).eligible.isEmpty)
    for target in [
      WindowSummary(id: c, app: "App", space: bar.near, floating: true),
      WindowSummary(id: c, app: "App", space: bar.near, listed: false),
      WindowSummary(id: c, app: "App", space: bar.near, inLayout: false),
    ] {
      var state = bar.state
      state.windows[2] = target
      #expect(state.groupTargets(for: target).isEmpty)
      #expect(Controller.groupMenu(for: source, state: state) { _ in } == nil)
      let drag = bar.drag(a, option: true)
      drag.move(to: CGPoint(x: 80, y: 14))
      drag.validate(state)
      #expect(drag.cancelled && drag.groupTarget == nil)
    }
    let menu = try #require(WindowMenu(spaces: bar.state.spaces, windows: bar.state.windows))
    #expect(!menu.showsSwapMain)
    #expect(AppBar.detail(source, label: "Build") == "Terminal: Build — Stack Group, 1 of 2")
  }

  @Test func parkedTargetRequiresItsSelectedSiblingToBeInTheLayout() throws {
    let point = CGPoint(x: 10, y: 14)
    for minimized in [nil, b] {
      let bar = Bar(grouped: true, minimized: minimized)
      let source = try #require(bar.state.windows.first { $0.id == c })
      let parked = try #require(bar.state.windows.first { $0.id == a })
      let availability = StackAvailability(bar.state, in: bar.near)
      var chosen: WindowAction?
      let menu = Controller.groupMenu(for: source, state: bar.state) { chosen = $0 }
      let drag = bar.drag(c, option: true)
      drag.move(to: point)
      if minimized == nil {
        let menu = try #require(menu)
        #expect(menu.items.map(\.title) == ["Terminal — Build (1)", "Terminal — Build (2)"])
        menu.performActionForItem(at: 0)
        #expect(chosen == .groupWindow(c, with: a))
        #expect(drag.groupTarget == a)
        #expect(drag.release(at: point, center: nil, centers: []) == chosen)
        #expect(availability.canEditStack(parked))
      } else {
        #expect(menu == nil && !availability.offersCommands(for: source))
        #expect(drag.groupTarget == nil)
        #expect(drag.release(at: point, center: nil, centers: []) == nil)
        #expect(!availability.canEditStack(parked))
        #expect(!availability.canSeparate(parked))
        #expect(bar.drag(a, option: true).eligible.isEmpty)
      }
    }
  }

  @Test func unavailablePreviousMemberDoesNotBlockNextOrDetach() throws {
    var model = SpaceModel(names: ["Work"])
    let space = model.focusedSpace
    for id in [a, b, c, x] { model.adopt(id) }
    model.group(b, with: a)
    model.group(c, with: a)
    model.focus(b)
    let home = try #require(model.space(space))
    let windows = home.windows.map {
      WindowSummary(
        id: $0, app: "Terminal", space: space, active: $0 == b,
        inLayout: $0 != a, stack: home.stackGroup(containing: $0))
    }
    let state = ObserverState(
      windows: windows,
      spaces: [
        SpaceSummary(id: space, name: "Work", screen: 1, shown: true, focused: true, layout: .stack)
      ])
    let availability = StackAvailability(state, in: space)
    let active = try #require(windows.first { $0.active })
    #expect(!availability.canEditStack(active))
    #expect(!availability.canCycle(active, .previous))
    #expect(availability.canCycle(active, .next))
    #expect(availability.canSeparate(active))
    #expect(state.groupTargets(for: active).map(\.id) == [x])
    let other = try #require(windows.first { $0.id == x })
    #expect(state.groupTargets(for: other).isEmpty)
  }

  @Test func unmodifiedDragKeepsOrdinaryMovement() {
    let bar = Bar(grouped: false)
    let drag = bar.drag(c, option: false)
    #expect(drag.eligible.isEmpty)
    drag.move(to: CGPoint(x: 10, y: 14))
    #expect(drag.groupTarget == nil)
    #expect(
      drag.release(at: CGPoint(x: 330, y: 14), center: nil, centers: [])
        == .sendWindow(c, to: bar.far))
    let reorder = bar.drag(c, option: false)
    #expect(
      reorder.release(at: CGPoint(x: 150, y: 14), center: 10, centers: [16, 48, 80])
        == .reorder(c, to: 0))
  }

  @Test func cancelledOptionDragIsTerminal() {
    let bar = Bar(grouped: false)
    let drag = bar.drag(c, option: true)
    drag.move(to: CGPoint(x: 10, y: 14))
    drag.cancel()
    drag.move(to: CGPoint(x: 10, y: 14))
    #expect(drag.groupTarget == nil)
    #expect(drag.release(at: CGPoint(x: 10, y: 14), center: nil, centers: []) == nil)
  }

  @Test func keyboardInspectorShowsBothAxesAndDispatchesEveryChange() throws {
    _ = NSApplication.shared
    var tracker = WindowTracker()
    tracker.reconcile(pid: a.pid, listed: [a], alive: nil)
    let name = try #require(tracker.name(of: a))
    let choices: [(String, WindowAnchor.Axes)] = [
      ("Preserve Width", .width), ("Preserve Height", .height),
      ("Preserve Size", [.width, .height]), ("Remove Anchor", []),
    ]
    var selected: WindowAction?
    var anchor: WindowAnchor?
    for (title, axes) in choices {
      let row = WindowSummary(
        id: a, app: "Terminal", name: name, space: SpaceID(rawValue: 1), active: true,
        anchor: anchor, canCaptureAnchor: true)
      let menu = Controller.anchorMenu(for: row) { selected = $0 }
      let checked = menu.items.filter { $0.state == .on }.map(\.title)
      #expect(checked == choices.filter { $0.1 == anchor?.axes }.map(\.0))
      let item = try #require(menu.item(withTitle: title))
      try #require(item.isEnabled)
      menu.performActionForItem(at: menu.index(of: item))
      #expect(selected == .preserve(name, axes))
      anchor = WindowAnchor(
        width: axes.contains(.width) ? 0.5 : nil, height: axes.contains(.height) ? 0.6 : nil)
    }
  }

  @Test func nestedBSPShortageReachesTheAnchorMenuAndVoiceOver() throws {
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), gap: 8, windows: [a, b, c, x])
    input.anchors = [a: .init(width: 0.6, height: nil), c: .init(width: 0.5, height: nil)]
    let window = WindowSummary(
      id: c, app: "Build", space: SpaceID(rawValue: 1), anchor: input.anchors[c],
      anchorOutcome: BSPLayout.arrange(input).anchorOutcomes[c])
    let line = "Width limited by other windows. Requested 50% (712 pt); available 514 pt."
    let status = try #require(AnchorStatus(window))
    #expect(status.warning)
    #expect(status.detail("Build") == "Build\n\(line)")
    let menu = Controller.anchorMenu(for: window) { _ in }
    #expect(menu.item(withTitle: line)?.accessibilityTitle() == line)
  }

  @Test func anchorMenuTargetsTheNamedLifetimeWithoutFocusingOrSamplingAParkedMember() throws {
    var bar = Bar(grouped: true)
    var model = SpaceModel(names: ["Near", "Far"])
    let space = model.focusedSpace
    for id in [a, b, c] { model.adopt(id) }
    model.group(b, with: a)
    model.focus(c)
    var session = SpaceSession(model: model)
    var tracker = WindowTracker()
    tracker.reconcile(pid: a.pid, listed: [a, b, c], alive: nil)
    func place(width: Double, display: UInt32) throws {
      let screen = DisplayDescriptor(
        id: display, isBuiltIn: display == 1,
        frame: DisplayFrame(x: 0, y: 0, width: width, height: 800))
      session.setup.displaysChanged([screen], model: model, saved: [:])
      let home = try #require(model.space(space))
      var input = LayoutInput(
        bounds: CGRect(x: 0, y: 0, width: width, height: 800), windows: home.windows,
        minimums: [c: CGSize(width: 700, height: 40)])
      input.anchors = session.anchors
      session.commit(
        LayoutPass(
          space: home, screen: display, role: display == 1 ? .builtIn : .external(1),
          layout: .stack,
          state: SpaceLayoutState(layout: .stack, primaryRatio: 0.5), input: input))
      bar.state.windows = home.windows.map { id in
        WindowSummary(
          id: id, app: "Terminal", title: "Build", name: tracker.name(of: id), space: space,
          active: id == model.focusTarget, concealed: id == a,
          stack: home.stackGroup(containing: id),
          anchor: session.anchors[id], anchorOutcome: session.anchorOutcome(for: id),
          canCaptureAnchor: session.anchorSource(for: id, in: space) != nil)
      }
    }
    var action: WindowAction?
    func menu(_ id: WindowID) throws -> NSMenu {
      let row = try #require(bar.state.windows.first { $0.id == id })
      return Controller.anchorMenu(for: row) { action = $0 }
    }
    func apply(_ action: WindowAction?) -> Bool {
      guard case .preserve(let name?, let axes) = action else { return false }
      return session.updateAnchor(of: name, preserving: axes, tracker: tracker)
    }

    try place(width: 1800, display: 20)
    let plain = try bar.render(width: 120, name: "no-anchor")
    let parked = try menu(a)
    #expect(parked.items.suffix(4).allSatisfy { !$0.isEnabled })
    let inactive = try #require(tracker.name(of: a))
    #expect(!apply(.preserve(inactive, .width)))
    let target = try menu(b)
    #expect(action == nil)
    #expect(
      target.items.suffix(4).map(\.title) == [
        "Preserve Width", "Preserve Height", "Preserve Size", "Remove Anchor",
      ])
    target.performActionForItem(at: target.indexOfItem(withTitle: "Preserve Width"))
    #expect(action == .preserve(tracker.name(of: b), .width))
    try #require(apply(action))
    #expect(session.anchors[b]?.width == 0.5)
    #expect(session.anchors[a] == nil && session.anchors[c] == nil)

    try place(width: 1200, display: 1)
    let limited = "Width limited by other windows. Requested 50% (600 pt); available 500 pt."
    let constrained = try menu(b)
    let warning = try #require(constrained.item(withTitle: limited))
    #expect(warning.accessibilityTitle() == limited)
    let status = try #require(AnchorStatus(bar.state.windows[1]))
    #expect(status.detail("Build (2)") == "Build (2)\n\(limited)")
    #expect(status.mark == "Anchored width! — ")
    #expect(constrained.item(withTitle: "Preserve Width")?.state == .on)
    let warned = try bar.render(width: 120, name: "limited")
    #expect(warned != plain)
    _ = try bar.render(width: 320, name: "limited-wide")
    _ = try bar.render(width: 90, name: "compact")

    try place(width: 1800, display: 20)
    let restored = try menu(b)
    #expect(restored.item(withTitle: limited) == nil)
    let resolved = try #require(AnchorStatus(bar.state.windows[1]))
    let message = "Width fits: 50% (900 pt)."
    #expect(resolved.detail("Build (2)") == "Build (2)\n\(message)")
    #expect(restored.item(withTitle: message)?.accessibilityTitle() == message)
    #expect(resolved.mark == "Anchored width — ")
    let fit = try bar.render(width: 120, name: "redocked")
    #expect(fit != warned && fit != plain)
    restored.performActionForItem(at: restored.indexOfItem(withTitle: "Remove Anchor"))
    try #require(apply(action))
    #expect(session.anchors.isEmpty)
    try place(width: 1800, display: 20)
    #expect(try bar.render(width: 120, name: "removed") == plain)
    #expect(session.model == model && session.model.focusTarget == c)

    tracker.reconcile(pid: b.pid, listed: [a, b, c], alive: nil, replaced: [b])
    target.performActionForItem(at: target.indexOfItem(withTitle: "Preserve Size"))
    #expect(!apply(action))
    #expect(session.anchors.isEmpty)
  }

  @Test(arguments: [CGFloat(320), 120, 90])
  func joinedIconsAndPreviewGiveWayToTheCompactMenu(width: CGFloat) throws {
    let bar = Bar(grouped: true)
    let grouped = try bar.render(width: width, name: "grouped-\(Int(width))")
    let plain = try Bar(grouped: false).render(width: width, name: "plain-\(Int(width))")
    let preview = try bar.render(width: width, name: "preview-\(Int(width))", preview: true)
    if width == 90 {
      #expect(grouped == plain && preview == grouped)
    } else {
      #expect(grouped != plain && preview != grouped)
    }
  }
}
