import BallastCore
import CoreGraphics
import Testing

private let a = WindowID(pid: 10, number: 41)
private let b = WindowID(pid: 10, number: 42)
private let sibling = WindowID(pid: 10, number: 43)
private let neighbor = WindowID(pid: 10, number: 44)
private let all: Set<WindowID> = [a, b, sibling, neighbor]
private let area = CGRect(x: 0, y: 0, width: 1000, height: 800)

private final class Rig {
  var routes = NativeTabRouting<String>(pid: 10)
  var session = SpaceSession(model: SpaceModel(names: ["Work"]))
  var recovery = Recovery()
  let client = ScriptedClient(Dictionary(uniqueKeysWithValues: all.map { ($0, area) }))
  lazy var desktop: TestDesktop<RoutedClient<ScriptedClient>> = {
    let routed = RoutedClient(client) { [unowned self] tile in
      routes.target(of: tile) { _, _ in true }
    }
    let desktop = TestDesktop(
      routed, screens: [ScreenArea(id: 1, frame: area, visible: area, primaryHeight: 800)])
    desktop.recoveryHost = { [unowned self] in routes.recoveryTarget(of: $0) }
    return desktop
  }()
  var space: Space { session.model.spaces[0] }

  init() throws {
    let display = DisplayDescriptor(
      id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800))
    session.setup.displaysChanged([display], model: session.model, saved: [:])
    list([a, sibling, neighbor], host: a)
    session.model.group(sibling, with: a)
    session.model.focus(sibling)
    try place()
    try #require(try desktop.store.load().hidden.map(\.window.id) == [a])
  }

  func list(_ listed: [WindowID]?, host: WindowID? = nil, alive: Set<WindowID> = all) {
    let delta = routes.reconcile(listed: listed, alive: alive) { $0 == host ? "bar" : nil }.delta
    let decisions = Dictionary(
      uniqueKeysWithValues: delta.added.map { ($0, Adoption.place(space: nil, floating: false)) })
    session.apply(delta, decisions: decisions, fixed: [], recovery: &recovery, key: desktop.key)
  }

  func place() throws {
    let pass = LayoutPass(
      space: space, screen: 1, role: .builtIn, layout: .stack, state: SpaceLayoutState(),
      input: LayoutInput(
        bounds: area, windows: space.windows.filter { routes.name(of: $0)?.target != nil }))
    let desk = desktop
    _ = try session.place(pass, desktop: desk) { _ in
      var applier = FrameApplier()
      var report = FrameReport()
      let frames = applier.read(pass.placed.map(\.window), client: desk.client, report: &report)
      applier.apply(pass.placed, current: frames, now: 0, client: desk.client, report: &report)
    }.get()
    #expect(session.save(to: desk))
  }
}

@Suite struct StackVisibilityRoutingTests {
  @Test(arguments: [a, sibling])
  func onlyConfirmedCloseDissolvesTheGroup(_ closing: WindowID) throws {
    let rig = try Rig()
    let survivor = closing == a ? sibling : a
    let before = rig.session.model
    let tile = rig.client.frames[sibling]
    let listed = [survivor, neighbor]
    for _ in 0...WindowTracker.closureMisses {
      rig.list(listed, host: a)
      rig.list(nil)
    }
    #expect(rig.session.model == before)
    #expect(Set(rig.session.concealer.concealed.keys) == [a])
    rig.list([a, sibling, neighbor], host: a)
    let moves = rig.client.moved.count
    for _ in 0..<WindowTracker.closureMisses {
      rig.list(listed, host: a, alive: Set(listed))
    }
    try rig.place()
    #expect(rig.space.windows == listed && rig.space.stackGroups.isEmpty)
    #expect(rig.session.model.focusTarget == survivor && rig.client.frames[survivor] == tile)
    #expect(rig.session.concealer.concealed.isEmpty && rig.session.overflowed.isEmpty)
    #expect(try rig.desktop.store.load().hidden.isEmpty)
    #expect(Array(rig.client.moved.dropFirst(moves)) == (closing == a ? [] : [a]))
  }

  @Test func lateTabProofRetargetsTheHideButNotTheStack() throws {
    let rig = try Rig()
    let before = rig.session.model
    let tile = rig.client.frames[sibling]
    rig.client.frames[b] = rig.client.frames[a]
    rig.list([b, sibling, neighbor])
    rig.list([b, sibling, neighbor], host: b)
    #expect(rig.routes.tile(for: a) == nil && rig.routes.tile(for: b) == a)
    #expect(rig.session.model == before)
    for _ in 0..<WindowTracker.closureMisses {
      rig.list([b, sibling, neighbor], host: b, alive: all.subtracting([a]))
    }
    #expect(rig.session.save(to: rig.desktop))
    #expect(try rig.desktop.store.load().hidden.map(\.window.id) == [b])
    let moves = rig.client.moved.count
    rig.session.model.focus(try #require(rig.routes.tile(for: b)))
    try rig.place()
    #expect(rig.client.frames[b] == tile && rig.session.model.focusTarget == a)
    #expect(rig.space.stackGroups.first?.active == a)
    #expect(try rig.desktop.store.load().hidden.map(\.window.id) == [sibling])
    rig.session.model.focus(sibling)
    try rig.place()
    #expect(Array(rig.client.moved.dropFirst(moves)) == [sibling, b, b, sibling])
    #expect(
      rig.space.windows == [a, sibling, neighbor] && rig.space.stackGroups.first?.active == sibling)
    #expect(try rig.desktop.store.load().hidden.map(\.window.id) == [b])
  }
}
