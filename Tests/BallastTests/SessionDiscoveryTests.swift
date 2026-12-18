import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import Ballast
@testable import BallastCore

private let a = WindowID(pid: 101, number: 1)
private let b = WindowID(pid: 101, number: 2)
private let c = WindowID(pid: 101, number: 3)
private let d = WindowID(pid: 101, number: 4)
private let e = WindowID(pid: 101, number: 5)
private let app = Data(repeating: 7, count: 32)
private let spaces = Configuration.defaults.spaceOrder
private let home = spaces[2]
private let ordinary = spaces[0]
private let seen = Date(timeIntervalSince1970: 0)

private func identity(_ id: WindowID) -> SessionMatcher.Identity {
  .init(app: app, document: Data(repeating: UInt8(id.number), count: 32))
}

private func hint(_ id: WindowID, at date: Date = seen, space: SpaceID = home) -> SessionHint {
  SessionHint(
    id: UUID(), identity: identity(id), space: space, floating: id == b, lastSeen: date)
}

private final class Run {
  let desk = Desktop()
  let discovery: SessionDiscovery
  var session = SpaceSession(model: SpaceModel(configuration: .defaults))
  var recovery: Recovery
  var config = Configuration.defaults
  var collections = 0

  init(store: SessionStore, saved: RecoveryState = RecoveryState()) {
    discovery = SessionDiscovery(store: store)
    recovery = Recovery(saved)
    config.appRules = [.init(bundleID: "test.editor", space: ordinary.rawValue, policy: .float)]
    let assignments = Dictionary(
      uniqueKeysWithValues: spaces.map {
        ($0, SpaceAssignment(role: $0 == spaces[1] ? .external(1) : .builtIn, layout: .stack))
      })
    session.setup.displaysChanged(
      desk.displays, model: session.model,
      saved: [.init(hasBuiltIn: true, externalCount: 1): SetupMapping(assignments: assignments)])
  }

  func list(
    _ ids: [WindowID], pid: Int32 = a.pid, fixed: Set<WindowID> = [], alive: Set<WindowID>? = nil
  ) {
    let delta = desk.tracker.reconcile(pid: pid, listed: ids, alive: alive)
    var decisions: [WindowID: Adoption] = [:]
    for id in delta.added {
      desk.frames[id] = CGRect(x: 30, y: 20, width: 400, height: 500)
      decisions[id] = recovery.listingDecision(for: desk.key(id)!) {
        config.adoption(of: "test.editor", resizable: !fixed.contains(id), title: "Same title")
      }
    }
    discovery.discover(
      delta, decisions: decisions, fixed: fixed, recovery: recovery, key: desk.key,
      closingProcess: desk.processStart)
    session.apply(delta, decisions: decisions, fixed: fixed, recovery: &recovery, key: desk.key)
  }

  func quitApps() {
    // The editor can quit after its last window has already disappeared.
    for pid in Set(desk.tracker.windows.map(\.pid)).union([a.pid]).sorted() {
      discovery.terminated(pid)
      let delta = desk.tracker.terminate(pid)
      discovery.discover(
        delta, decisions: [:], fixed: [], recovery: recovery, key: desk.key, closingProcess: nil)
      for id in delta.removed { session.remove(id) }
    }
  }

  func tick() {
    discovery.tick { _ in desk.processStart }
    checkpoint()
  }

  var group: StackGroup? { session.model.space(home)?.stackGroups.first }

  func rename(_ id: WindowID, _ label: String) {
    if let name = desk.tracker.name(of: id) { desk.tracker.rename(name, to: label) }
  }

  func checkpoint() {
    discovery.checkpoint(session, tracker: desk.tracker)
  }

  func edit(_ change: (inout SpaceModel) -> Void) {
    let before = session.model
    change(&session.model)
    discovery.edited(from: before, to: session.model)
    checkpoint()
  }

  func pass(
    complete: Bool = true, ignored: Set<WindowID> = [], during: () -> Void = {},
    evidence: (WindowID) -> SessionMatcher.Identity = identity
  ) throws {
    try collect { _ in
      let listed = desk.tracker.listed.union(ignored.subtracting(desk.tracker.windows))
      let identities = Dictionary(
        uniqueKeysWithValues: listed.map {
          (desk.key($0)!, evidence($0))
        })
      during()
      return .init(
        identities: identities, completeApps: complete ? Set(identities.values.map(\.app)) : [],
        ignored: ignored)
    }
  }

  func collect(_ batch: (Set<String>?) -> SessionDiscovery.Batch?) throws {
    desk.carried = recovery
    let result = discovery.reconcile(session: &session, desktop: desk, rename: rename) { bundles in
      collections += 1
      return batch(bundles)
    }
    _ = try result?.get()
    checkpoint()
    #expect(desk.activated.isEmpty)
  }

  func pass(documents: [WindowID: String], editor: Int32, key: SymmetricKey) throws {
    let identities = try #require(
      SessionEvidence.collect(
        enabled: discovery.store.generation != nil, listed: desk.tracker.listed,
        loadKey: { key }, bundleID: { $0 == editor ? "test.editor" : "test.viewer" },
        windowKey: desk.key,
        read: { id, _ in documents[id].map { "file:///Users/Test/Documents/\($0)" } }))
    try pass(evidence: { identities[self.desk.key($0)!]! })
  }

  var order: [WindowID] { session.model.space(home)!.windows }
}

private func stackHints(_ ids: [WindowID] = [a, b, c], in space: SpaceID = home) -> [SessionHint] {
  let group = UUID()
  return ids.enumerated().map { index, id in
    SessionHint(
      id: UUID(), identity: identity(id), space: space, floating: false, lastSeen: seen,
      nickname: "Local \(id.number)", group: .init(id: group, rank: index, selected: id == b),
      width: 0.375, height: id == c ? 0.625 : nil)
  }
}

@Suite final class SessionDiscoveryTests: Sendable {
  @Test @MainActor func consentToRestartUsesCurrentDisplaysAndRespectsEdits() throws {
    let box = SessionSandbox()
    let preferences = box.launch()
    let first = Run(store: preferences.store)
    first.config.appRules = []
    let other = WindowID(pid: 202, number: 4)
    first.list([a, b, c])
    first.list([other], pid: other.pid)
    try first.pass()
    #expect(first.collections == 0)
    preferences.setEnabled(true)
    try first.pass(documents: [a: "A", b: "B", c: "C", other: "D"], editor: a.pid, key: box.key)
    let destination = spaces[1]
    first.rename(b, "Saved label")
    first.rename(other, "Uncertain")
    first.edit { model in
      for id in [a, b, c, other] { model.move(id, to: destination) }
      model.group(b, with: a)
      model.selectInGroup(b)
    }
    let space = try #require(first.session.model.space(destination))
    let input = LayoutInput(bounds: first.desk.screens[1].frame, windows: space.windows)
    first.session.commit(
      LayoutPass(
        space: space, screen: 2, role: .external(1), layout: .stack,
        state: SpaceLayoutState(layout: .stack, primaryRatio: 0.5), input: input))
    let name = try #require(first.desk.tracker.name(of: b))
    let captured = try WindowObserver.commitAnchor(
      .width, for: name, session: &first.session, tracker: first.desk.tracker,
      restart: first.discovery, save: { $0.save(to: first.desk) })
    try #require(captured)
    first.checkpoint()

    let next = Run(store: box.launch(time: 30).store)
    next.desk.processStart = 20
    next.desk.screens.removeLast()
    next.session.setup.displaysChanged(next.desk.displays, model: next.session.model, saved: [:])
    let left = WindowID(pid: 303, number: 11)
    let right = WindowID(pid: 303, number: 12)
    let edited = WindowID(pid: 303, number: 13)
    let uncertain = WindowID(pid: 404, number: 14)
    next.list([uncertain], pid: uncertain.pid)
    next.list([edited, right], pid: right.pid)
    try next.pass(documents: [right: "B"], editor: right.pid, key: box.key)
    next.rename(edited, "New label")
    next.edit { $0.move(edited, to: home) }
    next.list([edited, right, left], pid: right.pid)
    try next.pass(documents: [left: "A", right: "B", edited: "C"], editor: right.pid, key: box.key)
    let restored = try #require(next.session.model.space(destination))
    #expect(next.session.setup.current?.display(of: destination) == 1)
    #expect(restored.windows == [left, right])
    #expect(restored.stackGroups.first?.members == [left, right])
    #expect(restored.stackGroups.first?.active == right)
    #expect(next.session.anchors[right]?.width == 0.5)
    #expect(next.desk.tracker.name(of: right)?.nickname == "Saved label")
    #expect(next.order == [edited])
    #expect(next.desk.tracker.name(of: edited)?.nickname == "New label")
    #expect(next.session.model.space(ordinary)?.floating == [uncertain])
    #expect(next.desk.tracker.name(of: uncertain)?.nickname == nil)
    #expect(next.session.model.focusedSpace == ordinary)
  }

  @Test(arguments: [604_799, 604_800])
  @MainActor func sameDocumentInTwoAppsExpiresPerWindowAfterAnotherRestart(age: Int) throws {
    let box = SessionSandbox()
    let preferences = box.launch(time: 10)
    preferences.setEnabled(true)
    let first = Run(store: preferences.store)
    first.config.appRules = []
    let viewer = WindowID(pid: 202, number: 2)
    first.list([a])
    first.list([viewer], pid: viewer.pid)
    try first.pass(documents: [a: "Shared", viewer: "Shared"], editor: a.pid, key: box.key)
    first.rename(a, "Editing")
    first.rename(viewer, "Reading")
    first.edit { model in
      model.move(a, to: home)
      model.move(viewer, to: home)
      model.group(viewer, with: a)
      model.selectInGroup(a)
    }

    // Only the viewer returns after the hourly renewal deadline.
    let partial = Run(store: box.launch(time: 3610).store)
    partial.desk.processStart = 3600
    partial.list([viewer], pid: viewer.pid)
    try partial.pass(documents: [viewer: "Shared"], editor: a.pid, key: box.key)
    #expect(partial.order == [viewer])
    #expect(partial.desk.tracker.name(of: viewer)?.nickname == "Reading")

    let next = Run(store: box.launch(time: 10 + Double(age)).store)
    next.desk.processStart = 604_000
    let reader = WindowID(pid: 303, number: 11)
    next.list([b])
    try next.pass(documents: [b: "New"], editor: b.pid, key: box.key)
    next.list([reader], pid: reader.pid)
    try next.pass(documents: [b: "New", reader: "Shared"], editor: b.pid, key: box.key)
    #expect(next.order == [reader])
    next.list([b, c])
    try next.pass(
      documents: [b: "New", c: "Shared", reader: "Shared"], editor: b.pid, key: box.key)

    let expired = age == 604_800
    #expect(next.order == (expired ? [reader] : [c, reader]))
    #expect(next.group?.members == (expired ? nil : [c, reader]))
    #expect(next.group?.active == (expired ? nil : c))
    #expect(next.desk.tracker.name(of: reader)?.nickname == "Reading")
    #expect(next.desk.tracker.name(of: c)?.nickname == (expired ? nil : "Editing"))
    #expect(next.session.model.space(ordinary)?.floating == (expired ? [b, c] : [b]))
    #expect(next.session.model.focusedSpace == ordinary)
  }

  @Test(arguments: [false, true])
  @MainActor func settingInvalidatesPendingMatchesAndCheckpoints(clear: Bool) throws {
    let box = SessionSandbox()
    let preferences = box.launch()
    preferences.setEnabled(true)
    let store = preferences.store
    let hints = stackHints()
    let initial = try #require(store.generation)
    _ = try #require(store.checkpoint(hints, closed: [], generation: initial))
    let run = Run(store: store)
    run.list([a])
    try run.pass()
    run.list([a, b])
    let rules = run.config.appRules
    let model = run.session.model
    let frames = run.desk.frames
    let emergency = try #require(run.desk.saved)
    let stale = try #require(store.generation)
    try run.pass(during: {
      if clear { preferences.clear() } else { preferences.setEnabled(false) }
    })
    #expect(run.session.model == model)
    #expect(run.desk.frames == frames)
    #expect(run.desk.saved == emergency)
    #expect(run.config.appRules == rules)
    #expect(run.desk.tracker.name(of: a)?.nickname == "Local 1")
    #expect(run.desk.tracker.name(of: b)?.nickname == nil)
    #expect(try box.file.read(using: box.key) == nil)
    if !clear {
      try run.pass()
      #expect(run.collections == 2)
      preferences.setEnabled(true)
    }
    #expect(store.checkpoint(hints, closed: [], generation: stale) == nil)
    run.list([a, b, c])
    try run.pass()
    #expect(run.order == [a])
    #expect(run.group == nil)
    let saved = store.load(try #require(store.generation))
    #expect(saved.count == 3)
    #expect(Set(saved.map(\.id)).isDisjoint(with: hints.map(\.id)))
  }

  @Test func unchangedPollStillTracksNicknameAndAnchorOnlyEdits() throws {
    let store = try launch(time: 0)
    let run = Run(store: store)
    run.list([a])
    try run.pass()
    let token = try #require(store.generation)
    let original = try stored
    for _ in 0..<10 { run.tick() }
    #expect(store.generation == token)
    #expect(try stored == original)
    run.rename(a, "Notes")
    run.checkpoint()
    #expect(store.load(try #require(store.generation)).first?.nickname == "Notes")
    run.session.anchors[a] = WindowAnchor(width: 0.5, height: nil)
    run.checkpoint()
    let next = Run(store: try launch())
    next.list([a])
    try next.pass()
    #expect(next.desk.tracker.name(of: a)?.nickname == "Notes")
    #expect(next.session.anchors[a]?.width == 0.5)
  }

  @Test func liveLabelsAndGroupsRoundTripWithoutBecomingIdentity() throws {
    let store = try launch(time: 0)
    let first = Run(store: store)
    first.config.appRules = []
    first.list([a, b, c])
    try first.pass()
    first.rename(a, "  Private  ")
    first.rename(b, "Private")
    first.edit { model in
      model.group(c, with: a)
      model.group(b, with: a)
      model.selectInGroup(c)
    }
    let saved = store.load(try #require(store.generation))
    #expect(saved.map(\.nickname) == ["Private", nil, "Private"])
    #expect(saved.map(\.group?.rank) == [0, 1, 2])
    #expect(!String(reflecting: saved).contains("Private"))
    let next = Run(store: try launch())
    next.list([b, c, a])
    try next.pass()
    let group = try #require(next.session.model.space(ordinary)?.stackGroups.first)
    #expect(group.members == [a, c, b])
    #expect(group.active == c)
    #expect(Set(next.session.concealer.concealed.keys) == [a, b])
    #expect(next.desk.tracker.name(of: a)?.nickname == "Private")
    #expect(next.desk.tracker.name(of: b)?.nickname == "Private")
    #expect(next.desk.tracker.name(of: c)?.nickname == nil)
    next.rename(a, "")
    next.discovery.edited(a)
    next.checkpoint()
    let cleared = next.discovery.store
    #expect(cleared.load(try #require(cleared.generation)).first?.nickname == nil)
  }

  fileprivate enum Resume: CaseIterable { case uninterrupted, exactFirst, lateFirst }

  @Test(arguments: Resume.allCases, [false, true])
  fileprivate func missingSelectionAndNewerChoiceSurviveLateArrival(
    resume: Resume, select: Bool
  ) throws {
    let store = try launch(stackHints())
    var run = Run(store: store)
    run.list([c])
    try run.pass()
    #expect(run.group == nil)
    #expect(run.session.anchors[c]?.height == 0.625)
    run.list([c, a])
    try run.pass()
    #expect(run.group?.members == [a, c])
    #expect(run.group?.active == a)
    if select { run.edit { $0.selectInGroup(c) } }
    let saved = store.load(try #require(store.generation))
    let selected = saved.filter { $0.group?.selected == true }.map(\.record.identity)
    #expect(selected == [identity(select ? c : b)])
    #expect(saved[1].lastSeen == seen)
    if resume != .uninterrupted {
      try #require(run.session.save(to: run.desk))
      run = Run(store: try launch(time: 11), saved: try #require(run.desk.saved))
      if resume == .lateFirst {
        run.list([b])
        try run.pass()
        #expect(run.group == nil)
      }
      run.list(resume == .lateFirst ? [b, a] : [a, c])
      try run.pass()
      #expect(run.session.anchors[a]?.width == 0.375)
    }
    run.list([c, b, a])
    try run.pass()
    run.discovery.changed()
    try run.pass()
    #expect(run.order == [a, b, c])
    #expect(run.group?.members == [a, b, c])
    #expect(run.group?.active == (select ? c : b))
    #expect(run.desk.tracker.name(of: b)?.nickname == "Local 2")
    let final = run.discovery.store
    let hints = final.load(try #require(final.generation))
    #expect(hints.map(\.group?.rank) == [0, 1, 2])
    #expect(hints.map(\.group?.selected) == [false, !select, select])
  }

  @Test(arguments: [
    ([a, c], [b, d, a, c]), ([a, b], [c, d, a, b]), ([a, b, d], [c, d, a, b]),
    ([a, c, e], [b, d, a, c, e]),
  ])
  func interruptedStackReunitesInSavedOrder(initial: [WindowID], returns: [WindowID]) throws {
    let members = returns.sorted { $0.number < $1.number }
    let first = Run(store: try launch(stackHints(members)))
    for end in initial.indices {
      first.list(Array(initial[...end]))
      try first.pass()
    }
    try #require(first.session.save(to: first.desk))
    let next = Run(store: try launch(time: 11), saved: try #require(first.desk.saved))
    for end in returns.indices {
      next.list(Array(returns[...end]))
      try next.pass()
    }
    #expect(next.session.model.space(home)?.stackGroups.map(\.members) == [members])
    next.discovery.changed()
    try next.pass()
    #expect(next.order == members)
    #expect(next.group?.members == members)
    #expect(next.group?.active == b)
    let store = next.discovery.store
    let saved = store.load(try #require(store.generation))
    #expect(saved.compactMap(\.group?.rank) == Array(members.indices))
    #expect(saved.filter { $0.group?.selected == true }.map(\.record.identity) == [identity(b)])
  }

  @Test(arguments: [false, true])
  func selectionSupersedesAnotherLiveFragmentBeforeTheLastReturn(twoRuns: Bool) throws {
    let members = [a, b, c, d] + (twoRuns ? [e] : [])
    let first = Run(store: try launch(stackHints(members)))
    for listing in [[a], [a, c], [a, c, d]] {
      first.list(listing)
      try first.pass()
    }
    try #require(first.session.save(to: first.desk))
    let store = try launch(time: 11)
    let next = Run(store: store, saved: try #require(first.desk.saved))
    let returns = twoRuns ? [[b, e], [b, e, a], [b, e, a, c]] : [[a], [a, b], [a, b, c]]
    for listing in returns {
      next.list(listing)
      try next.pass()
    }
    if twoRuns {
      #expect(next.session.model.space(home)?.stackGroup(containing: b)?.members == [b, e])
    }
    #expect(next.session.model.space(home)?.stackGroup(containing: a)?.members == [a, c])
    let choices = twoRuns ? [c, e, a] : [c]
    for choice in choices {
      next.edit { $0.selectInGroup(choice) }
      next.checkpoint()
      let saved = store.load(try #require(store.generation))
      let selected = saved.filter { $0.group?.selected == true }.map(\.record.identity)
      #expect(selected == [identity(choice)])
    }
    next.list(members)
    try next.pass()
    #expect(next.group?.members == members)
    #expect(next.group?.active == choices.last)
    next.discovery.changed()
    try next.pass()
    #expect(next.order == members)
    #expect(next.group?.active == choices.last)
  }

  fileprivate enum FragmentEdit: CaseIterable { case ungroup, select, selectBeforePartial, ignore }

  @Test(arguments: FragmentEdit.allCases)
  fileprivate func interruptedFragmentsRespectEdits(_ edit: FragmentEdit) throws {
    let extra = edit == .selectBeforePartial ? [e] : []
    let members = [a, b, c, d] + extra
    let first = Run(store: try launch(stackHints(members)))
    first.list([a, b] + extra)
    try first.pass()
    try #require(first.session.save(to: first.desk))
    let next = Run(store: try launch(time: 11), saved: try #require(first.desk.saved))
    next.list([c, d])
    try next.pass()
    #expect(next.group?.members == [c, d])
    switch edit {
    case .ungroup: next.edit { $0.ungroup(containing: c) }
    case .select, .selectBeforePartial: next.edit { $0.selectInGroup(d) }
    case .ignore: break
    }
    next.list([c, d, a, b])
    if edit == .selectBeforePartial {
      try next.pass()
      next.list([c, d, a, b, e])
    }
    if edit == .ignore {
      try next.pass(ignored: [d])
      let space = try #require(next.session.model.space(home))
      #expect(space.stackGroup(containing: a)?.members == [a, b])
      #expect(space.stackGroup(containing: c)?.members == [c, d])
      next.discovery.changed()
    }
    try next.pass()
    #expect(next.group?.members == (edit == .ungroup ? [a, b] : members))
    #expect(next.group?.active == (edit == .select || edit == .selectBeforePartial ? d : b))
    #expect(next.session.model.space(home)?.stackGroups.count == 1)
  }

  @Test(arguments: [false, true])
  func lateSiblingCannotUndoDetachOrUngroup(ungroup: Bool) throws {
    let run = Run(store: try launch(stackHints()))
    run.list([a, c])
    try run.pass()
    run.edit { model in
      if ungroup { model.ungroup(containing: a) } else { model.detachFromGroup(c) }
    }
    #expect(run.group == nil)
    run.list([a, b, c])
    try run.pass()
    #expect(run.group?.members == (ungroup ? nil : [a, b]))
    #expect(run.session.model.space(home)?.stackGroup(containing: c) == nil)
    let store = run.discovery.store
    let saved = store.load(try #require(store.generation))
    #expect(saved.first { $0.record.identity == identity(c) }?.group == nil)
  }

  @Test(arguments: ["", "New"])
  func delayedEvidenceCannotUndoLabelOrGroupingEdits(label: String) throws {
    let run = Run(store: try launch(stackHints()))
    run.config.appRules = []
    run.list([a, b, c])
    try run.pass(evidence: { _ in .init(app: app) })
    run.rename(a, "Previous")
    run.rename(a, label)
    run.discovery.edited(a)
    run.edit { $0.group(c, with: b) }
    try run.pass()
    #expect(run.order.isEmpty)
    #expect(run.desk.tracker.name(of: a)?.nickname == (label.isEmpty ? nil : label))
    #expect(run.session.model.space(ordinary)?.stackGroups.first?.members == [b, c])
    #expect(run.session.anchors.isEmpty)
    let store = run.discovery.store
    let saved = store.load(try #require(store.generation))
    #expect(saved.first?.nickname == (label.isEmpty ? nil : label))
    #expect(saved.map(\.width) == [nil, nil, nil])
  }

  @Test func duplicateIgnoredAndUnmatchedWindowsGetNoProperties() throws {
    let extra = WindowID(pid: a.pid, number: 4)
    let run = Run(store: try launch(stackHints()))
    run.list([a, b, c, extra])
    try run.pass(ignored: [c], evidence: { identity($0 == b ? a : $0) })
    #expect(run.order.isEmpty)
    #expect(run.session.anchors.isEmpty)
    #expect(run.session.model.spaces.flatMap(\.stackGroups).isEmpty)
    for id in [a, b, c, extra] { #expect(run.desk.tracker.name(of: id)?.nickname == nil) }
  }

  @Test(arguments: [false, true])
  func lateSiblingRechecksEarlierMatch(ignore: Bool) throws {
    let run = Run(store: try launch(stackHints([a, b])))
    run.list([a])
    try run.pass()
    #expect(run.order == [a])
    run.list([a, b, c])
    try run.pass(
      ignored: ignore ? [a] : [],
      evidence: { identity(!ignore && $0 == c ? a : $0) })
    #expect(run.order == [a, b])
    #expect(run.group == nil)
    #expect(run.desk.tracker.name(of: c)?.nickname == nil)
    #expect(run.desk.tracker.name(of: b)?.nickname == "Local 2")
  }

  @Test func fixedWindowsAndOtherSpacesCannotJoinTheRun() throws {
    var hints = stackHints()
    hints[2] = SessionHint(
      id: hints[2].id, identity: identity(c), space: ordinary, floating: false, lastSeen: seen,
      group: hints[2].group)
    let run = Run(store: try launch(hints))
    run.list([a, b, c], fixed: [b])
    try run.pass()
    #expect(run.session.model.spaces.flatMap(\.stackGroups).isEmpty)
    #expect(run.session.model.space(home)?.floating == [b])
    #expect(run.session.model.space(ordinary)?.windows == [c])
  }

  @Test(arguments: [ordinary, spaces[1]])
  func draggingAnIgnoredWindowCancelsItsFirstTitleRule(target: SpaceID) {
    let off = SessionStore(enabled: false, file: SessionFile(url: directory.appending(path: "off")))
    let discovery = SessionDiscovery(store: off)
    var config = Configuration.defaults
    config.appRules = [
      .init(bundleID: "editor", policy: .ignore),
      .init(
        bundleID: "editor", space: home.rawValue, policy: .float,
        match: .init(field: .title, comparison: .contains, value: "Jira")),
    ]
    var model = SpaceModel(configuration: config)
    let decision = discovery.titles.opening(
      a, config: config, bundleID: "editor", resizable: true,
      title: "New Tab", identifier: nil, home: ordinary)
    model.adopt(a, as: decision)
    #expect(discovery.titles.contains(a))
    let moved = discovery.moveAttached(a, to: target, model: &model)
    #expect(moved == (target != ordinary))
    #expect(!discovery.titleChanged(a, title: "Jira board", model: &model))
    #expect(model.isAttached(a))
    #expect(model.spaceID(containing: a) == target)
  }

  @Test func editsCancelTitleRulesEvenWithoutSessionRestoration() {
    let off = SessionStore(enabled: false, file: SessionFile(url: directory.appending(path: "off")))
    let discovery = SessionDiscovery(store: off)
    var config = Configuration.defaults
    config.appRules = [
      .init(
        bundleID: "editor", space: home.rawValue, policy: .float,
        match: .init(field: .title, comparison: .equals, value: "Document"))
    ]
    var model = SpaceModel(configuration: config)
    for id in [a, b, c, d, e] {
      let decision = discovery.titles.opening(
        id, config: config, bundleID: "editor", resizable: true,
        title: nil, identifier: nil, home: ordinary)
      model.adopt(id, as: decision)
    }
    let before = model
    model.move(a, to: spaces[1])
    model.setFloating(b, true)
    model.group(c, with: d)
    discovery.edited(from: before, to: model)
    discovery.edited(e)  // Nickname edit.
    for id in [a, b, c, d, e] {
      #expect(!discovery.titleChanged(id, title: "Document", model: &model))
    }
    #expect(model.space(home)?.windows.isEmpty == true)
  }

  @Test func exactRecoveryKeepsStacksAndAnchorsWithOptInOff() throws {
    let first = Run(store: try launch(stackHints()))
    first.list([a, b, c])
    try first.pass()
    let off = SessionStore(enabled: false, file: SessionFile(url: directory.appending(path: "off")))
    let second = Run(store: off, saved: try #require(first.desk.saved))
    second.list([c, b, a])
    try second.pass()
    #expect(second.collections == 0)
    #expect(second.group?.members == [a, b, c])
    #expect(second.group?.active == b)
    #expect(second.session.anchors == first.session.anchors)
    #expect(second.desk.tracker.name(of: a)?.nickname == nil)
  }

  private let elapsed = Mutex<TimeInterval>(0)
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  deinit { try? FileManager.default.removeItem(at: directory) }

  private func launch(_ hints: [SessionHint]? = nil, time: Double = 10) throws -> SessionStore {
    let store = SessionStore(
      enabled: true, file: SessionFile(url: directory.appending(path: "Session/latest")),
      loadKey: { SymmetricKey(data: Data(repeating: 9, count: 32)) },
      clock: { [self] in Date(timeIntervalSince1970: time + elapsed.withLock { $0 }) })
    if let hints {
      let generation = try #require(store.generation)
      _ = try #require(store.checkpoint(hints, closed: [], generation: generation))
    }
    return store
  }

  private var stored: Data {
    get throws { try Data(contentsOf: directory.appending(path: "Session/latest")) }
  }

  @Test @MainActor func delayedLaunchKeyRestoresOnlyRecentUneditedArrivals() throws {
    let box = SessionSandbox()
    let store = try launch([hint(a), hint(b), hint(c)])
    let original = try stored
    box.defaults.set("on", forKey: "sessionRestoration")
    let preferences = SessionPreferences(
      defaults: box.defaults, store: store, provision: { false }, resetKey: { false })
    let run = Run(store: store)
    run.list([a])
    elapsed.withLock { $0 = 3590 }
    run.list([a, b, c])
    run.discovery.edited(b)
    try run.pass()
    #expect(run.collections == 0)
    #expect(run.session.model.space(ordinary)?.windows == [a, b, c])
    #expect(try stored == original)
    elapsed.withLock { $0 = 3600 }
    try run.pass()
    #expect(preferences.error == nil)
    #expect(run.order == [c])
    #expect(run.session.model.space(ordinary)?.windows == [a, b])
    #expect(try stored != original)
  }

  @Test func titleReadsAllProcessesOfOneBundleAndReusesTheStoreKey() throws {
    let loads = Mutex(0)
    let store = SessionStore(
      enabled: true, file: SessionFile(url: directory.appending(path: "Session/latest")),
      loadKey: {
        loads.withLock { $0 += 1 }
        return SymmetricKey(data: Data(repeating: 9, count: 32))
      }, clock: { [self] in seen.addingTimeInterval(elapsed.withLock { $0 }) })
    let run = Run(store: store)
    let peer = WindowID(pid: 202, number: 3)
    let reader = WindowID(pid: 303, number: 4)
    let terminal = WindowID(pid: 404, number: 5)
    let editor = "test.editor"
    let apps = [
      a.pid: editor, peer.pid: editor, reader.pid: "test.reader", terminal.pid: "test.terminal",
    ]
    for id in [a, peer, reader, terminal] { run.list([id], pid: id.pid) }
    var reads: [WindowID: Int] = [:]
    func pass() throws {
      try run.collect { bundles in
        guard
          let identities = SessionEvidence.collect(
            enabled: true, listed: run.desk.tracker.listed, loadKey: store.evidenceKey,
            bundles: bundles, bundleID: { apps[$0] }, windowKey: run.desk.key,
            read: { id, _ in
              reads[id, default: 0] += 1
              return "file:///Users/Test/Document\(id.number)"
            })
        else { return nil }
        return .init(identities: identities, completeApps: Set(identities.values.map(\.app)))
      }
    }
    try pass()
    let initial = try stored
    for _ in 1...10 {
      elapsed.withLock { $0 += 2 }
      run.discovery.titleChanged(in: editor)
      try pass()
    }
    #expect(reads == [a: 11, peer: 11, reader: 1, terminal: 1])
    #expect(try stored == initial)
    run.list([a, b])
    try pass()
    run.discovery.edited(b)
    try pass()
    #expect(reads == [a: 13, b: 2, peer: 13, reader: 3, terminal: 3])
    for _ in 1...16 {
      run.discovery.titleChanged(in: "test.terminal")
      try pass()
    }
    elapsed.withLock { $0 = 3600 }
    run.discovery.titleChanged(in: editor)
    try pass()
    #expect(reads == [a: 14, b: 3, peer: 14, reader: 4, terminal: 20])
    #expect(run.collections == 30)
    #expect(loads.withLock { $0 } == 1)
  }

  @Test func staggeredArrivalsRenewTogetherEveryHour() throws {
    let store = try launch()
    let run = Run(store: store)
    run.list([a])
    try run.pass()
    elapsed.withLock { $0 = 600 }
    run.list([a, b])
    try run.pass()
    var snapshot = try stored
    var writes: [Int] = []
    for minute in stride(from: 20, through: 190, by: 10) {
      elapsed.withLock { $0 = Double(minute * 60) }
      try run.pass()
      let current = try stored
      if current != snapshot {
        writes.append(minute)
        snapshot = current
        let saved = store.load(try #require(store.generation))
        #expect(saved.map(\.lastSeen) == [store.now, store.now])
      }
    }
    #expect(writes == [60, 120, 180])
    #expect(run.collections == 5)
  }

  @Test func lateTitleUsesTheOtherAppsLastClaimForAStack() throws {
    let reader = WindowID(pid: 202, number: 2)
    let other = SessionMatcher.Identity(
      app: Data(repeating: 8, count: 32), document: identity(reader).document)
    let members = stackHints([a, reader])
    let saved = SessionHint(
      id: members[1].id, identity: other, space: home, floating: false, lastSeen: seen,
      group: members[1].group)
    let run = Run(store: try launch([members[0], saved]))
    run.list([a])
    run.list([reader], pid: reader.pid)
    elapsed.withLock { $0 = 31 }
    try run.pass(evidence: { $0 == reader ? other : .init(app: app) })
    #expect(run.order == [reader])
    run.discovery.titleChanged(in: "test.editor")
    try run.collect { bundles in
      #expect(bundles == ["test.editor"])
      return .init(identities: [run.desk.key(a)!: identity(a)], completeApps: [app])
    }
    #expect(run.group?.members == [a, reader])
  }

  @Test func unchangedEvidencePassesWriteOnceThenOncePerHour() throws {
    let run = Run(store: try launch())
    run.list([a])
    try run.pass()
    let first = try stored
    for minute in 1...30 {
      elapsed.withLock { $0 = Double(minute) * 60 }
      run.discovery.changed()
      try run.pass()
    }
    #expect(run.collections == 31)
    #expect(try stored == first)
    elapsed.withLock { $0 = 61 * 60 }
    try run.pass()
    #expect(run.collections == 32)
    #expect(try stored != first)
  }

  @Test(arguments: [false, true])
  func unidentifiableWindowRetriesOnlyWhileNewThenBindsInPlace(peer: Bool) throws {
    let saved = hint(a)
    let store = try launch([saved])
    let run = Run(store: store)
    let windows = peer ? [a, b] : [a]
    run.list(windows)
    func unidentified(_ id: WindowID) -> SessionMatcher.Identity {
      id == a ? .init(app: app) : identity(a)
    }
    try run.pass(evidence: unidentified)
    elapsed.withLock { $0 = 10 }
    try run.pass(evidence: unidentified)
    #expect(run.collections == 2)
    elapsed.withLock { $0 = 30 }
    try run.pass(evidence: unidentified)
    #expect(run.collections == 3)
    for minute in 1...30 {
      elapsed.withLock { $0 = 31 + Double(minute) * 60 }
      try run.pass(evidence: unidentified)
    }
    #expect(run.collections == 3)
    #expect(run.session.model.space(home)?.windows.contains(a) != true)
    elapsed.withLock { $0 = 3700 }
    try run.pass()
    #expect(run.collections == 4)
    #expect(run.order.isEmpty)
    #expect(run.session.model.space(ordinary)?.windows == windows)
    #expect(run.session.concealer.concealed.isEmpty)
    #expect(run.desk.moves.isEmpty)
    let checkpoint = store.load(try #require(store.generation))
    #expect(checkpoint.map(\.record.identity) == windows.map(identity))
    #expect(checkpoint.first?.id == saved.id)
    #expect(checkpoint.first?.space == ordinary)
    #expect(checkpoint.first?.floating == true)
  }

  @Test func changeAt59MinutesDoesNotPostponeTheRenewalPass() throws {
    let run = Run(store: try launch())
    run.list([a])
    try run.pass()
    let first = try stored
    elapsed.withLock { $0 = 3599 }
    run.discovery.changed()
    try run.pass()
    #expect(try stored == first)
    elapsed.withLock { $0 = 3600 }
    try run.pass()
    #expect(run.collections == 3)
    #expect(try stored != first)
  }

  @Test(arguments: [120, 600, 601])
  func changeEventAfterTheRetryWindowStillRestores(seconds: Int) throws {
    let run = Run(store: try launch([hint(a)]))
    run.list([a])
    func unidentified(_: WindowID) -> SessionMatcher.Identity { .init(app: app) }
    try run.pass(evidence: unidentified)
    elapsed.withLock { $0 = 31 }
    try run.pass(evidence: unidentified)
    #expect(run.session.model.space(home)?.windows.contains(a) != true)
    elapsed.withLock { $0 = Double(seconds) }
    run.discovery.titleChanged(in: "test.editor")
    try run.pass()
    #expect(run.collections == 3)
    #expect(run.order == (seconds <= 600 ? [a] : []))
    #expect(run.session.model.space(ordinary)?.windows == (seconds <= 600 ? [] : [a]))
  }

  @Test(arguments: [false, true])
  func lateMatchKeepsItsSlotAndStackLink(siblingAlreadyOpen: Bool) throws {
    let hints = stackHints([b, a], in: ordinary)
    let store = try launch(hints)
    let run = Run(store: store)
    run.config.appRules = []
    let windows = siblingAlreadyOpen ? [d, a, b, e] : [d, b, e]
    run.list(windows)
    try run.pass(evidence: { $0 == b ? .init(app: app) : identity($0) })
    elapsed.withLock { $0 = 601 }
    run.discovery.titleChanged(in: "test.editor")
    try run.pass()
    #expect(run.session.model.space(ordinary)?.windows == windows)
    #expect(run.session.model.space(ordinary)?.stackGroups.isEmpty == true)
    #expect(run.session.concealer.concealed.isEmpty)
    #expect(run.session.anchors[b] == nil)
    #expect(run.desk.tracker.name(of: b)?.nickname == "Local 2")
    let saved = store.load(try #require(store.generation))
    let bound = try #require(saved.first { $0.id == hints[0].id })
    #expect(bound.nickname == "Local 2")
    #expect(bound.group == hints[0].group)
    if !siblingAlreadyOpen {
      run.list(windows + [a])
      try run.pass()
      let space = try #require(run.session.model.space(ordinary))
      #expect(space.windows == [d, b, a, e])
      #expect(space.stackGroups.first?.members == [b, a])
      #expect(space.stackGroups.first?.active == b)
    }
  }

  @Test func reverseArrivalOverridesRulesWithoutChangingFocus() throws {
    let store = try launch([hint(a), hint(b), hint(c)])
    let run = Run(store: store)
    for listing in [[c], [c, b], [c, b, a]] {
      run.list(listing)
      try run.pass()
      #expect(run.order == Array(listing.reversed()))
      #expect(Set(run.session.concealer.concealed.keys) == Set(listing))
      #expect(run.session.model.focusedSpace == ordinary)
    }
    #expect(run.session.model.space(home)?.floating == [b])
    try run.pass()
    #expect(run.collections == 3)
    let before = run.session.model
    run.session.model.reorder(c, to: 0)
    run.session.model.move(b, to: ordinary)
    run.session.model.setFloating(a, true)
    run.discovery.edited(from: before, to: run.session.model)
    run.checkpoint()
    run.discovery.changed()
    try run.pass()
    #expect(run.order == [c, a])
    #expect(run.session.model.space(home)?.floating == [a])
    let saved = store.load(try #require(store.generation))
    #expect(saved.filter { $0.space == home }.map(\.record.identity) == [identity(c), identity(a)])
    #expect(saved.first { $0.record.identity == identity(b) }?.space == ordinary)
  }

  @Test(arguments: [a, b], [true, false])
  func missingRankSurvivesASecondInterruption(missing: WindowID, missingFirst: Bool) throws {
    let hints = [hint(a), hint(b), hint(c)]
    let store = try launch(hints)
    let run = Run(store: store)
    let present = [c, b, a].filter { $0 != missing }
    run.list(present)
    try run.pass()
    let intermediate = store.load(try #require(store.generation))
    #expect(intermediate.map(\.id) == hints.map(\.id))
    #expect(intermediate.first { $0.record.identity == identity(missing) }?.lastSeen == seen)
    let restart = Run(store: try launch(), saved: try #require(run.desk.saved))
    restart.list(missingFirst ? [missing] : present)
    try restart.pass()
    restart.list([c, b, a])
    try restart.pass()
    #expect(restart.order == [a, b, c])
    #expect(restart.session.model.space(home)?.floating == [b])
    #expect(Set(restart.session.concealer.concealed.keys) == [a, b, c])
  }

  fileprivate enum Listing: CaseIterable {
    case uninterrupted, missing, edited, ignored
  }

  @Test(arguments: Listing.allCases)
  fileprivate func exactSurvivorJoinsAnEarlierReturn(listing: Listing) throws {
    let survivor = WindowID(pid: 202, number: 2)
    let other = SessionMatcher.Identity(
      app: Data(repeating: 8, count: 32), document: identity(survivor).document)
    let first = hint(a, space: ordinary)
    let second = SessionHint(
      id: UUID(), identity: other, space: ordinary, floating: false,
      lastSeen: seen.addingTimeInterval(2))
    let store = try launch([first, second])
    var exact = RecoveryState()
    let key = try #require(Desktop().key(survivor))
    exact.spaces = [.init(id: ordinary.rawValue, windows: [key], tiled: [key])]
    let run = Run(store: store, saved: exact)
    run.config.appRules = [.init(bundleID: "test.editor", space: home.rawValue, policy: .float)]
    run.list([a])
    try run.pass()
    #expect(run.session.model.space(ordinary)?.windows == [a])

    let both: Set<WindowID> = [a, survivor]
    if listing == .edited { run.discovery.edited(a) }
    if listing != .uninterrupted { run.list([], alive: both) }
    run.list([survivor], pid: survivor.pid, alive: both)
    let protected = listing == .edited || listing == .ignored
    let frames = run.desk.frames
    let expected = protected ? [survivor, a] : [a, survivor]
    func checkOrder() throws {
      try run.pass(
        ignored: listing == .ignored ? [a] : [],
        evidence: { $0 == survivor ? other : identity($0) })
      #expect(run.desk.tracker.windows == both)
      #expect(run.session.model.space(ordinary)?.windows == expected)
      let saved = store.load(try #require(store.generation))
      #expect(saved.map(\.id) == (protected ? [second.id, first.id] : [first.id, second.id]))
      let renewed = try #require(saved.first { $0.id == second.id }?.lastSeen)
      #expect(store.now.timeIntervalSince(renewed) < 3600)
      #expect(run.session.concealer.concealed.isEmpty)
      #expect(run.desk.frames == frames)
      #expect(run.desk.moves.isEmpty)
    }

    #expect(run.desk.tracker.listed.contains(a) == (listing == .uninterrupted))
    try checkOrder()
    run.list([a], alive: both)
    #expect(run.desk.tracker.listed == both)
    try checkOrder()
    let collections = run.collections
    run.discovery.changed()
    try checkOrder()
    #expect(run.collections == collections + 1)
  }

  fileprivate enum Interruption: CaseIterable {
    case uninterrupted, together, returnFirst, survivorFirst, edited, ignored, editedSurvivor
  }

  @Test(arguments: Interruption.allCases, [false, true])
  fileprivate func missingSurvivorAcrossLaunches(interruption: Interruption, middle: Bool) throws {
    let second = WindowID(pid: 202, number: 2)
    let last = WindowID(pid: 303, number: 3)
    let all = middle ? [a, second, last] : [a, second]
    let present = all.filter { $0 != second }
    func evidence(_ id: WindowID) -> SessionMatcher.Identity {
      .init(app: Data(repeating: UInt8(id.number), count: 32), document: identity(id).document)
    }
    let hints = all.map { id in
      SessionHint(
        id: UUID(), identity: evidence(id), space: ordinary, floating: false,
        lastSeen: id == a ? seen : seen.addingTimeInterval(2))
    }
    let keys = all.dropFirst().compactMap(Desktop().key)
    var exact = RecoveryState()
    exact.spaces = [.init(id: ordinary.rawValue, windows: keys, tiled: keys)]
    var run = Run(store: try launch(hints), saved: exact)
    func check(_ listing: [WindowID], expected: [WindowID], saved: [WindowID]) throws {
      for id in listing { run.list([id], pid: id.pid, alive: Set(all)) }
      try run.pass(evidence: evidence)
      #expect(run.session.model.space(ordinary)?.windows == expected)
      let store = run.discovery.store
      let checkpoint = store.load(try #require(store.generation))
      #expect(checkpoint.map(\.record.identity) == saved.map(evidence))
      #expect(run.session.concealer.concealed.isEmpty)
      #expect(run.desk.moves.isEmpty)
    }

    try check(present, expected: present, saved: all)
    let snapshot = try #require(run.desk.saved)
    let carriedOrder = [second] + present
    #expect(snapshot.spaces.first { $0.id == ordinary.rawValue }?.windows.map(\.id) == carriedOrder)
    if interruption == .edited {
      run.discovery.edited(a)
      run.checkpoint()
    } else if interruption == .ignored {
      run.discovery.changed()
      try run.pass(ignored: [a], evidence: evidence)
    }
    if interruption != .uninterrupted {
      run = Run(store: try launch(time: 11), saved: snapshot)
    }
    if interruption == .returnFirst {
      try check(present, expected: present, saved: all)
    } else if interruption == .survivorFirst {
      let survivors = Array(all.dropFirst())
      try check(survivors, expected: survivors, saved: all)
    }
    if interruption == .editedSurvivor {
      run.list([second], pid: second.pid, alive: Set(all))
      run.discovery.edited(second)
    }
    let protected = [.edited, .ignored, .editedSurvivor].contains(interruption)
    let expected = protected ? carriedOrder : all
    try check(all, expected: expected, saved: expected)
    try check(all, expected: expected, saved: expected)
    run.discovery.changed()
    try check(all, expected: expected, saved: expected)

    // Once every rank is settled, even a conflicting exact order must win.
    run = Run(store: try launch(time: 12), saved: snapshot)
    try check(all, expected: carriedOrder, saved: carriedOrder)
  }

  fileprivate enum DelayedRank: CaseIterable {
    case survivor, survivorAfterRestart, returnAfterRestart
    case editedReturn, ignoredReturn, editedSurvivor, ignoredSurvivor, expired
  }

  @Test(arguments: DelayedRank.allCases)
  fileprivate func lateDocumentOnAnUnchangedListing(delay: DelayedRank) throws {
    let second = WindowID(pid: 202, number: 2)
    let last = WindowID(pid: 303, number: 3)
    let all = [a, second, last]
    func evidence(_ id: WindowID) -> SessionMatcher.Identity {
      .init(app: Data(repeating: UInt8(id.number), count: 32), document: identity(id).document)
    }
    let hints = all.map { id in
      SessionHint(
        id: UUID(), identity: evidence(id), space: ordinary, floating: id == second,
        lastSeen: id == a ? seen : seen.addingTimeInterval(2))
    }
    let keys = all.dropFirst().compactMap(Desktop().key)
    var exact = RecoveryState()
    exact.spaces = [.init(id: ordinary.rawValue, windows: keys, tiled: keys)]
    var run = Run(store: try launch(hints), saved: exact)
    for id in [a, last] { run.list([id], pid: id.pid, alive: Set(all)) }
    try run.pass(evidence: evidence)
    if delay == .survivorAfterRestart || delay == .returnAfterRestart {
      run = Run(store: try launch(time: 11), saved: try #require(run.desk.saved))
    }
    for id in all { run.list([id], pid: id.pid, alive: Set(all)) }
    let missing = delay == .returnAfterRestart ? a : second
    func incomplete(_ id: WindowID) -> SessionMatcher.Identity {
      id == missing ? .init(app: evidence(id).app) : evidence(id)
    }
    try run.pass(evidence: incomplete)
    let store = run.discovery.store
    let carried = [second, a, last]
    #expect(run.session.model.space(ordinary)?.windows == carried)
    #expect(store.load(try #require(store.generation)).map(\.id) == hints.map(\.id))

    var ignored: Set<WindowID> = []
    switch delay {
    case .editedReturn: run.discovery.edited(a)
    case .editedSurvivor: run.discovery.edited(second)
    case .ignoredReturn: ignored.insert(a)
    case .ignoredSurvivor: ignored.insert(second)
    default: break
    }
    let eligible = [.survivor, .survivorAfterRestart, .returnAfterRestart].contains(delay)
    let expiry = hints[1].lastSeen.addingTimeInterval(7 * 24 * 60 * 60)
    let advance = delay == .expired ? expiry.timeIntervalSince(store.now) : 5
    elapsed.withLock { $0 = advance }
    let collections = run.collections
    try run.pass(ignored: ignored, evidence: eligible ? evidence : incomplete)
    #expect(run.collections == collections + 1)
    try run.pass(ignored: ignored, evidence: evidence)
    #expect(run.collections == collections + 1)
    #expect(run.session.model.space(ordinary)?.windows == (eligible ? all : carried))
    #expect(run.session.model.space(ordinary)?.floating.isEmpty == true)
    #expect(run.session.concealer.concealed.isEmpty)
    #expect(run.desk.moves.isEmpty)
    let saved = store.load(try #require(store.generation))
    let expected = delay == .expired ? [hints[0], hints[2]] : hints
    #expect(saved.map(\.id) == expected.map(\.id))
  }

  fileprivate enum Gap: CaseIterable {
    case immediate, late, interrupted, editedReturn, ignoredReturn, editedSurvivor
  }

  @Test(arguments: Gap.allCases)
  fileprivate func returningMiddleWindowJoinsExactSurvivors(gap: Gap) throws {
    let second = WindowID(pid: 202, number: 2)
    let last = WindowID(pid: 303, number: 3)
    let all = [a, second, last]
    func evidence(_ id: WindowID) -> SessionMatcher.Identity {
      .init(app: Data(repeating: UInt8(id.number), count: 32), document: identity(id).document)
    }
    let hints = all.map { id in
      SessionHint(
        id: UUID(), identity: evidence(id), space: ordinary, floating: false,
        lastSeen: id == second ? seen : seen.addingTimeInterval(2))
    }
    let keys = [a, last].compactMap(Desktop().key)
    var exact = RecoveryState()
    exact.spaces = [.init(id: ordinary.rawValue, windows: keys, tiled: keys)]
    var run = Run(store: try launch(hints), saved: exact)
    let delayed = gap != .immediate
    func incomplete(_ id: WindowID) -> SessionMatcher.Identity {
      id == a && delayed ? .init(app: evidence(id).app) : evidence(id)
    }
    func check(_ expected: [WindowID], saved: [WindowID]) throws {
      #expect(run.session.model.space(ordinary)?.windows == expected)
      let store = run.discovery.store
      let checkpoint = store.load(try #require(store.generation))
      #expect(checkpoint.map(\.record.identity) == saved.map(evidence))
      #expect(run.session.concealer.concealed.isEmpty)
      #expect(run.desk.moves.isEmpty)
    }

    for id in [a, last] { run.list([id], pid: id.pid, alive: Set(all)) }
    try run.pass(evidence: incomplete)
    try check([a, last], saved: all)
    run.list([second], pid: second.pid, alive: Set(all))
    try run.pass(evidence: incomplete)
    let provisional = [second, a, last]
    try check(delayed ? provisional : all, saved: all)
    if gap == .interrupted {
      run = Run(store: try launch(time: 11), saved: try #require(run.desk.saved))
      for id in all { run.list([id], pid: id.pid, alive: Set(all)) }
      try run.pass(evidence: incomplete)
      try check(provisional, saved: all)
    }
    if gap == .editedReturn { run.discovery.edited(second) }
    if gap == .editedSurvivor { run.discovery.edited(a) }
    let ignored: Set<WindowID> = gap == .ignoredReturn ? [second] : []
    let vetoed = [.editedReturn, .ignoredReturn, .editedSurvivor].contains(gap)
    let expected = vetoed ? provisional : all
    let before = run.collections
    elapsed.withLock { $0 = 5 }
    try run.pass(ignored: ignored, evidence: evidence)
    #expect(run.collections == before + (delayed ? 1 : 0))
    try check(expected, saved: expected)

    // No fast retry once the relationship is resolved or vetoed.
    let collections = run.collections
    elapsed.withLock { $0 = 60 }
    try run.pass(ignored: ignored, evidence: evidence)
    #expect(run.collections == collections)
    try check(expected, saved: expected)

    // Hourly refresh and a forced change each collect once and keep the order.
    elapsed.withLock { $0 = 3605 }
    try run.pass(ignored: ignored, evidence: evidence)
    #expect(run.collections == collections + 1)
    try check(expected, saved: expected)
    run.discovery.changed()
    try run.pass(ignored: ignored, evidence: evidence)
    #expect(run.collections == collections + 2)
    try check(expected, saved: expected)

    // A restart from the carried order reaches the same result.
    run = Run(store: try launch(time: 12), saved: try #require(run.desk.saved))
    for id in all { run.list([id], pid: id.pid, alive: Set(all)) }
    try run.pass(ignored: ignored, evidence: evidence)
    try check(expected, saved: expected)
  }

  @Test func incompleteListingAndAmbiguousDocumentsDoNotRetarget() throws {
    let run = Run(store: try launch([hint(a), hint(c)]))
    run.list([a, b, c])
    try run.pass(complete: false)
    #expect(run.order.isEmpty)
    try run.pass(evidence: { id in identity(id == b ? a : id) })
    #expect(run.order == [c])
    #expect(run.session.model.space(ordinary)?.windows == [a, b])
    run.list([a], alive: [a, b, c])
    try run.pass(complete: false)
    #expect(run.order == [c])
    run.list([a, c], alive: [a, c])
    run.list([a, c], alive: [a, c])
    try run.pass()
    #expect(run.order == [c])
    #expect(run.session.model.space(ordinary)?.windows == [a])
    #expect(Set(run.session.concealer.concealed.keys) == [c])
  }

  @Test(arguments: [true, false], [true, false])
  func closingADuplicateCannotReviveItsHint(unresolved: Bool, complete: Bool) throws {
    let saved = hint(a)
    let store = try launch([saved])
    let run = Run(store: store)
    run.list([a, b, c])
    try run.pass(
      complete: complete,
      evidence: { id in
        if id == c { return unresolved ? .init(app: app) : identity(c) }
        return identity(a)
      })
    #expect(run.session.model.space(ordinary)?.windows == [a, b, c])
    #expect(run.order.isEmpty)
    #expect(run.session.concealer.concealed.isEmpty)
    let checkpoint = store.load(try #require(store.generation))
    #expect(!checkpoint.contains { $0.id == saved.id })

    // The tracker requires two confirmed absences before discarding B.
    run.list([a, c], alive: [a, c])
    run.list([a, c], alive: [a, c])
    try run.pass()
    #expect(run.session.model.space(ordinary)?.windows == [a, c])
    #expect(run.order.isEmpty)
    #expect(run.session.concealer.concealed.isEmpty)
    #expect(run.desk.moves.isEmpty)
  }

  @Test func repeatedRefusalWaitsThirtySecondsAndReportsOnce() throws {
    let run = Run(store: try launch([hint(a)]))
    run.list([a])
    run.desk.refused = a
    var attempts = 0
    func attempt(at seconds: Int) throws {
      elapsed.withLock { $0 = Double(seconds) }
      run.desk.beforeEligibility = { attempts += 1 }
      try run.pass()
    }
    #expect(throws: TransitionRefusal.self) { try attempt(at: 0) }
    for tick in 1...10 {
      run.discovery.titleChanged(in: "test.editor")
      try attempt(at: tick * 2)
    }
    try attempt(at: 29)
    #expect(attempts == 1 && run.collections == 1)
    try attempt(at: 30)
    #expect(attempts == 2 && run.collections == 2)
    #expect(run.order.isEmpty)
    run.desk.refused = nil
    try attempt(at: 59)
    #expect(attempts == 2)
    try attempt(at: 60)
    #expect(attempts == 3 && run.order == [a])
  }

  fileprivate enum Wake: CaseIterable { case listing, edit, display }

  @Test(arguments: Wake.allCases)
  fileprivate func changesWakeARefusedRestore(event: Wake) throws {
    let run = Run(store: try launch([hint(a)]))
    run.list([a, b])
    run.desk.refused = a
    #expect(throws: TransitionRefusal.self) { try run.pass() }
    run.desk.refused = nil
    elapsed.withLock { $0 = 2 }
    switch event {
    case .listing: run.list([a, b, c])
    case .edit: run.discovery.edited(b)
    case .display: run.discovery.changed()
    }
    try run.pass()
    #expect(run.order == [a])
  }

  @Test func failedHideDoesNotUndoDuplicateEvidence() throws {
    let run = Run(store: try launch(stackHints([a, c])))
    run.list([a, b, c])
    run.desk.refused = c
    #expect(throws: TransitionRefusal.self) {
      try run.pass(evidence: { identity($0 == b ? a : $0) })
    }
    #expect(run.session.anchors.isEmpty)
    #expect(run.desk.tracker.name(of: c)?.nickname == nil)
    #expect(run.session.model.space(ordinary)?.windows == [a, b, c])
    #expect(run.desk.activated.isEmpty)
    run.checkpoint()
    run.desk.refused = nil
    run.list([a, c], alive: [a, c])
    run.list([a, c], alive: [a, c])
    try run.pass()
    #expect(run.session.model.space(ordinary)?.windows == [a])
    #expect(run.order == [c])
    #expect(Set(run.session.concealer.concealed.keys) == [c])
  }

  @Test(arguments: [
    (WindowAction.reorder(c, to: 0), [a, b]),
    (.reorder(c, to: 1), [a, b]),
    (.groupWindow(c, with: a), [b]),
    (.swapMain, [b]),
  ])
  func lateMatchOnlyYieldsToParticipants(action: WindowAction, waiting: [WindowID]) throws {
    let hints = [hint(a), hint(b), hint(c)]
    let store = try launch(hints)
    let run = Run(store: store)
    run.config.appRules = []
    run.list([a, b, c, d])
    try run.pass(evidence: { $0 == d ? .init(app: app) : identity($0) })
    try #require(run.order.isEmpty)
    run.session.model.focus(c)
    let before = run.session.model
    let step = WindowActions.plan(action, model: &run.session.model, context: ActionContext())
    try #require(step == .arrange)
    run.discovery.edited(from: before, to: run.session.model, action: action)
    run.checkpoint()
    let remaining = store.load(try #require(store.generation))
    let expected = waiting.map(identity)
    #expect(remaining == hints.filter { expected.contains($0.record.identity) })
    try run.pass()
    #expect(run.order == waiting)
    #expect(run.session.model.space(ordinary)?.windows.contains(c) == true)
  }

  @Test(arguments: [
    (WindowAction.reorder(c, to: 0), [c, d], [a, b]),
    (.swapMain, [c, a, d], [b]),
    (.exchange(a), [c, a, d], [b]),
    (.groupWindow(c, with: a), [d], [a, b, c]),
  ])
  func compareExitRestoresOnlyUneditedDocuments(
    action: WindowAction, staying: [WindowID], returning: [WindowID]
  ) throws {
    let hints = [hint(a), hint(b), hint(c)]
    let store = try launch(hints)
    let run = Run(store: store)
    run.config.appRules = []
    run.list([a, b, c, d])
    try run.pass(evidence: { $0 == d ? .init(app: app) : identity($0) })
    try #require(run.order.isEmpty)
    run.desk.frontmost = c.pid
    run.desk.focused = c
    run.session.model.focus(c)
    try run.session.startComparison(focused: c, desktop: run.desk)
    try run.session.selectComparison(b, desktop: run.desk)
    run.desk.activated.removeAll()
    run.desk.focused = c

    let previous = run.session.comparison
    let (step, rollback) = run.session.beginAction(
      action, context: ActionContext(), desktop: run.desk)
    try #require(step == .arrange)
    if case .groupWindow = action {
      // A refused group must leave both proposed participants eligible.
      run.desk.refused = a
      #expect(throws: TransitionRefusal.self) {
        _ = try run.session.arrangeDetached(rollback: rollback, desktop: run.desk)?.get()
      }
      run.desk.refused = nil
      #expect(run.session.model == rollback.model)
    } else {
      _ = try run.session.arrangeDetached(rollback: rollback, desktop: run.desk)?.get()
    }
    run.checkpoint()
    try run.discovery.finishAction(action, from: rollback.model, to: run.session.model) {
      try #require(run.session.comparison.needsPlacement(after: previous, desktop: run.desk))
      try run.pass()
    }
    #expect(run.session.model.space(ordinary)?.windows == staying)
    #expect(run.order == returning)
    let records = store.load(try #require(store.generation))
    let expected = returning.map(identity)
    let retained = hints.filter { expected.contains($0.record.identity) }.map(\.id)
    #expect(records.filter { $0.space == home }.map(\.id) == retained)
  }

  @Test(arguments: [true, false])
  func trackChangesPreserveTheWindowCrossedByTheFocusedTile(split: Bool) throws {
    let saved = hint(c)
    let store = try launch([hint(b), saved])
    let run = Run(store: store)
    run.config.appRules = []
    run.list([a, b, c, d])
    try run.pass(evidence: { $0 == d ? .init(app: app) : identity($0) })
    run.session.model.focus(b)
    var input = LayoutInput(bounds: run.desk.screens[0].frame, windows: [a, b, c, d])
    input.preferences.trackGroupSize = 3
    let change =
      split
      ? TrackLayout.split(.init(), input, window: b)
      : TrackLayout.group(.init(), input, window: b, toward: .next)
    let position = try #require(change.position)
    run.discovery.edited(b)
    run.session.model.reorderTile(b, after: input.moveTrackTile(b, to: position))
    #expect(run.session.model.space(ordinary)?.windows == [a, c, b, d])
    run.checkpoint()
    let records = store.load(try #require(store.generation))
    #expect(records.filter { $0.space == home } == [saved])
    try run.pass()
    #expect(run.order == [c])
    #expect(run.session.model.space(ordinary)?.windows == [a, b, d])
  }

  @Test func preciseDropFramesDoNotCancelLateMatchesOnEitherDisplay() throws {
    let hints = [hint(a), hint(b), hint(c)]
    let store = try launch(hints)
    let run = Run(store: store)
    run.config.appRules = []
    run.list([a, b, c, d])
    run.session.model.move(c, to: spaces[1])
    try run.pass(evidence: { $0 == d ? .init(app: app) : identity($0) })
    let before = run.session.model
    let miniature = try #require(
      run.session.miniature(dragging: b, to: spaces[1], desktop: run.desk))
    let drop = try #require(miniature.drop(.before(c), name: run.desk.tracker.name(of:)))
    _ = try run.session.drop(drop, tracker: run.desk.tracker, desktop: run.desk).get()
    run.discovery.edited(from: before, to: run.session.model, action: .drop(drop))
    var applier = FrameApplier()
    var report = FrameReport()
    for space in run.session.shownSpaces(affectedBy: drop) {
      applier.apply(
        try #require(run.session.placedFrames[space]), current: run.desk.frames, now: 0,
        client: run.desk, report: &report)
    }
    for id in [a, c] {
      let change = WindowObserver.noteFrame(
        id, frame: try #require(run.desk.frames[id]), fullscreen: false, applier: &applier,
        restart: run.discovery)
      #expect(change == .own)
    }
    run.checkpoint()
    #expect(store.load(try #require(store.generation)).map(\.id) == [hints[0].id, hints[2].id])
    try run.pass()
    #expect(run.order == [a, c])
    #expect(run.session.model.space(spaces[1])?.windows == [b])
  }

  @Test @MainActor func packageAndFlatDocumentReturnTogether() throws {
    let box = SessionSandbox()
    let preferences = box.launch()
    preferences.setEnabled(true)
    let first = Run(store: preferences.store)
    first.list([a, b])
    try first.pass(documents: [a: "Notes.rtfd", b: "Plan.txt"], editor: a.pid, key: box.key)
    first.edit { model in
      model.move(a, to: home)
      model.move(b, to: home)
    }
    let next = Run(store: box.launch(time: 30).store)
    next.desk.processStart = 20
    next.list([c, d])
    try next.pass(documents: [c: "Plan.txt", d: "Notes.rtfd/"], editor: c.pid, key: box.key)
    #expect(next.order == [d, c])
  }

  @Test func unresolvedPeerAloneDoesNotRetireAUniqueMatch() throws {
    let run = Run(store: try launch([hint(a)]))
    run.list([a, c])
    try run.pass(evidence: { $0 == c ? .init(app: app) : identity(a) })
    #expect(run.session.model.space(ordinary)?.windows == [a, c])
    #expect(run.desk.moves.isEmpty)
    try run.pass()
    #expect(run.order == [a])
    #expect(run.session.model.space(ordinary)?.windows == [c])
    #expect(Set(run.session.concealer.concealed.keys) == [a])
  }

  @Test(arguments: [false, true], [false, true])
  @MainActor func closingBeforePeerResolutionRetiresOnlyTheClosedDocument(
    untitledPeer: Bool, quit: Bool
  ) throws {
    let box = SessionSandbox()
    let preferences = box.launch(time: 10)
    preferences.setEnabled(true)
    let first = Run(store: preferences.store)
    first.list([a])
    try first.pass(documents: [a: "Report"], editor: a.pid, key: box.key)
    first.rename(a, "Editing")
    first.edit { $0.move(a, to: home) }

    let store = SessionStore(
      enabled: true, file: box.file, loadKey: { [key = box.key] in key },
      clock: { [self] in Date(timeIntervalSince1970: 30 + elapsed.withLock { $0 }) })
    let second = Run(store: store)
    second.desk.processStart = 20
    let peers = untitledPeer ? [c] : []
    second.list([b] + peers)
    try second.pass(documents: [b: "Report"], editor: b.pid, key: box.key)
    #expect(second.order == (untitledPeer ? [] : [b]))
    #expect(second.desk.tracker.name(of: b)?.nickname == (untitledPeer ? nil : "Editing"))

    // A single omission is not a close, even when the app subsequently quits.
    second.list(peers, alive: Set(peers))
    try second.pass(documents: [:], editor: b.pid, key: box.key)
    #expect(store.load(try #require(store.generation)).count == 1)
    if quit {
      second.quitApps()
    } else {
      second.list(peers, alive: Set(peers))
      elapsed.withLock { $0 = 15 }
      second.tick()
    }
    try second.pass(documents: [:], editor: b.pid, key: box.key)
    #expect(second.session.model.spaceID(containing: b) == nil)
    #expect(store.load(try #require(store.generation)).count == (quit ? 1 : 0))

    let third = Run(store: box.launch(time: 50).store)
    third.desk.processStart = 40
    third.list([d])
    try third.pass(documents: [d: "Report"], editor: d.pid, key: box.key)
    #expect(third.order == (quit ? [d] : []))
    #expect(third.session.model.space(ordinary)?.floating == (quit ? [] : [d]))
    #expect(third.desk.tracker.name(of: d)?.nickname == (quit ? "Editing" : nil))
  }

  fileprivate enum Return: CaseIterable {
    case alone, withPeer, editedAlone, editedWithPeer
  }

  @Test(arguments: Return.allCases, [false, true])
  fileprivate func quitBeforePeerResolutionKeepsLatestPlacement(
    scenario: Return, restartBallast: Bool
  ) throws {
    let previous = SessionHint(
      id: UUID(), identity: identity(a), space: home, floating: false, lastSeen: seen,
      nickname: "Original")
    let store = try launch([previous])
    let run = Run(store: store)
    let peer = scenario == .withPeer || scenario == .editedWithPeer
    let edited = scenario == .editedAlone || scenario == .editedWithPeer
    run.list(peer ? [a, b] : [a])
    func evidence(_ id: WindowID) -> SessionMatcher.Identity {
      id == a ? identity(a) : .init(app: app)
    }
    try run.pass(evidence: evidence)
    #expect(run.order == (peer ? [] : [a]))
    if edited {
      run.rename(a, "Edited")
      run.discovery.edited(a)
      run.edit { $0.move(a, to: spaces[1]) }
      let immediate = store.load(try #require(store.generation))
      #expect(!immediate.contains { $0.space == home || $0.nickname == "Original" })
      try run.pass(evidence: evidence)
    }
    run.quitApps()
    try run.pass()
    let expectedSpace = edited ? spaces[1] : home
    let expectedName = edited ? "Edited" : "Original"
    let saved = store.load(try #require(store.generation))
    #expect(saved.map(\.space) == [expectedSpace])
    #expect(saved.map(\.nickname) == [expectedName])

    elapsed.withLock { $0 = 20 }
    let next = restartBallast ? Run(store: try launch()) : run
    next.desk.processStart = 20
    next.list([c])
    try next.pass(evidence: { _ in identity(a) })
    #expect(next.session.model.spaceID(containing: c) == expectedSpace)
    #expect(next.desk.tracker.name(of: c)?.nickname == expectedName)
  }

  @Test(arguments: [false, true])
  func lateEvidenceOfEditRetiresOnlyTheSupersededHint(complete: Bool) throws {
    let other = hint(c)
    let store = try launch([hint(a), other])
    let run = Run(store: store)
    run.list([a, b])
    try run.pass(evidence: { _ in .init(app: app) })
    run.edit { $0.move(a, to: spaces[1]) }
    try run.pass(complete: complete, evidence: { $0 == a ? identity(a) : .init(app: app) })
    run.quitApps()
    try run.pass()
    let saved = store.load(try #require(store.generation))
    #expect(saved.filter { $0.space == home } == [other])
    let current = saved.filter { $0.space == spaces[1] }
    #expect(current.map(\.record.identity) == (complete ? [identity(a)] : []))
  }

  @Test func refusedPeerHideCannotReviveAnEditedPlacement() throws {
    let other = hint(c)
    let store = try launch([hint(a), other])
    let run = Run(store: store)
    run.list([a, c])
    try run.pass(evidence: { _ in .init(app: app) })
    run.edit { $0.move(a, to: spaces[1]) }
    run.desk.refused = c
    #expect(throws: TransitionRefusal.self) { try run.pass() }
    run.checkpoint()
    #expect(store.load(try #require(store.generation)) == [other])
    #expect(run.session.model.spaceID(containing: a) == spaces[1])
    #expect(run.desk.activated.isEmpty)
  }

  @Test(arguments: [false, true])
  func closeAfterIncompleteSweepOrRefusedHidePreservesMissingPeer(complete: Bool) throws {
    let store = try launch([hint(a), hint(b)])
    let run = Run(store: store)
    run.list([a])
    if complete {
      run.desk.refused = a
      #expect(throws: TransitionRefusal.self) { try run.pass() }
    } else {
      try run.pass(complete: false)
    }
    #expect(run.order.isEmpty)
    run.list([], alive: [])
    run.list([], alive: [])
    elapsed.withLock { $0 = 15 }
    run.tick()
    try run.pass()
    let saved = store.load(try #require(store.generation))
    #expect(saved.map(\.record.identity) == [identity(b)])
    #expect(saved.first?.lastSeen == seen)
  }

  @Test func closeUsesTheLatestDocumentWhileAPeerIsUnresolved() throws {
    let store = try launch([hint(a), hint(b), hint(c)])
    let run = Run(store: store)
    run.list([a])
    try run.pass()
    #expect(run.order == [a])
    run.list([a, d])
    try run.pass(evidence: { $0 == a ? identity(b) : .init(app: app) })
    run.list([d], alive: [d])
    run.list([d], alive: [d])
    elapsed.withLock { $0 = 15 }
    run.tick()
    try run.pass(evidence: { _ in .init(app: app) })
    let saved = store.load(try #require(store.generation))
    #expect(saved.map(\.record.identity) == [identity(c)])
  }

  @Test @MainActor func ignoreFixedExpiryDeletedSpaceAndSameProcess() throws {
    let removed = Configuration(spaces: [.init(id: 100, name: "Gone")]).spaceOrder[0]
    let run = Run(store: try launch([hint(a), hint(b, space: removed), hint(c)]))
    run.list([b, c], fixed: [c])
    try run.pass(ignored: [a])
    #expect(run.session.model.spaceID(containing: a) == nil)
    #expect(run.session.model.space(ordinary)?.windows == [b])
    #expect(run.order == [c])
    #expect(run.session.model.space(home)?.floating == [c])
    #expect(run.desk.moves.allSatisfy { $0 == c })
    let preferences = SessionSandbox().resume(run.discovery.store)
    preferences.clear()
    try #require(preferences.cleared)
    _ = try launch([hint(a), hint(b, at: seen.addingTimeInterval(1))], time: 1)
    let past = Run(store: try launch(time: 604_800))
    past.list([a, b])
    try past.pass()
    try past.pass()
    #expect(past.order.isEmpty)
    #expect(past.session.model.space(ordinary)?.windows == [a, b])
    #expect(past.desk.moves.isEmpty)
  }

  @Test func exactAndEmergencyRecoveryWinBeforeOptionalPlacement() throws {
    var recovery = RecoveryState()
    let desk = Desktop()
    let first = try #require(desk.key(a))
    let hidden = try #require(desk.key(b))
    recovery.spaces = [.init(id: ordinary.rawValue, windows: [first], tiled: [first])]
    recovery.hidden = [.init(window: hidden, restore: .init(x: 5, y: 10, width: 500, height: 300))]
    let run = Run(store: try launch([hint(a), hint(b)]), saved: recovery)
    run.list([b, a])
    try run.pass()
    #expect(run.order.isEmpty)
    #expect(run.session.model.space(ordinary)?.windows == [a, b])
    #expect(run.session.model.space(ordinary)?.floating == [b])
    #expect(run.recovery.leftover.hidden == recovery.hidden)
    #expect(run.desk.moves.isEmpty)
  }

  @Test(arguments: [true, false])
  func userEditBeforeEvidenceSupersedesTheHint(propertyOnly: Bool) throws {
    let store = try launch([hint(a)])
    let run = Run(store: store)
    run.list([a, b])
    try run.pass(evidence: { _ in .init(app: app) })
    if propertyOnly {
      run.discovery.edited(a)
    } else {
      let before = run.session.model
      run.session.model.reorder(a, to: 1)
      run.discovery.edited(from: before, to: run.session.model, action: .reorder(a, to: 1))
    }
    try run.pass()
    #expect(run.order.isEmpty)
    #expect(run.session.model.space(ordinary)?.windows == (propertyOnly ? [a, b] : [b, a]))
    #expect(run.desk.moves.isEmpty)
    #expect(store.load(try #require(store.generation)).allSatisfy { $0.space == ordinary })
  }

  @Test(arguments: [true, false])
  func delayedMatchRespectsOnlyCommittedAnchorEdits(saved: Bool) throws {
    let previous = SessionHint(
      id: UUID(), identity: identity(a), space: home, floating: false, lastSeen: seen, width: 0.375)
    let store = try launch([previous])
    let run = Run(store: store)
    run.config.appRules = []
    run.list([a, b])
    try run.pass(evidence: { _ in .init(app: app) })
    let space = try #require(run.session.model.space(ordinary))
    let input = LayoutInput(bounds: run.desk.screens[0].frame, windows: space.windows)
    run.session.commit(
      LayoutPass(
        space: space, screen: 1, role: .builtIn, layout: .stack,
        state: SpaceLayoutState(layout: .stack, primaryRatio: 0.5), input: input))
    let name = try #require(run.desk.tracker.name(of: a))
    do {
      let changed = try WindowObserver.commitAnchor(
        .width, for: name, session: &run.session, tracker: run.desk.tracker,
        restart: run.discovery, save: { saved && $0.save(to: run.desk) })
      try #require(saved && changed)
      #expect(run.session.anchors[a]?.width == 0.5)
    } catch TransitionRefusal.notSaved {
      try #require(!saved)
      #expect(run.session.anchors[a] == nil)
    }
    run.checkpoint()
    try run.pass()
    #expect(run.session.model.spaceID(containing: a) == (saved ? ordinary : home))
    #expect(run.session.anchors[a]?.width == (saved ? 0.5 : 0.375))
    if saved { #expect(run.desk.moves.isEmpty) }
    let hints = store.load(try #require(store.generation))
    let current = try #require(hints.first { $0.record.identity == identity(a) })
    #expect(current.space == (saved ? ordinary : home))
    #expect(current.width == (saved ? 0.5 : 0.375))
  }

  @Test func delayedResizeVetoesRestorationButOwnAndFullscreenFramesDoNot() throws {
    let run = Run(store: try launch(stackHints()))
    run.list([a, b, c])
    try run.pass(evidence: { _ in .init(app: app) })
    var applier = FrameApplier()
    var report = FrameReport()
    let target = CGRect(x: 10, y: 20, width: 500, height: 500)
    applier.apply(
      [a, b, c].map { WindowFrame($0, target) }, current: run.desk.frames, now: 0,
      client: run.desk, report: &report)
    let resized = target.insetBy(dx: 0, dy: 20)
    run.desk.frames[a] = resized
    run.desk.frames[c] = run.desk.screens[0].frame
    for id in [a, b, c] {
      _ = WindowObserver.noteFrame(
        id, frame: try #require(run.desk.frames[id]), fullscreen: id == c, applier: &applier,
        restart: run.discovery)
    }
    run.desk.frames[c] = target
    try run.pass()
    #expect(run.session.model.space(ordinary)?.windows == [a])
    #expect(run.desk.frames[a] == resized)
    #expect(run.session.anchors[a] == nil)
    #expect(run.desk.tracker.name(of: a)?.nickname == nil)
    #expect(run.group?.members == [b, c])
    #expect(run.order == [b, c])
    #expect(Set(run.session.concealer.concealed.keys) == [b, c])
  }

  @Test func lateDocumentHonorsMoveAndKeepsUnrelatedPeerEligible() throws {
    let store = try launch(stackHints([a, b]))
    let run = Run(store: store)
    run.list([b, a])
    try run.pass(evidence: { _ in .init(app: app) })
    let before = run.session.model
    run.session.model.move(b, to: spaces[1])
    run.discovery.edited(from: before, to: run.session.model)
    try run.pass()
    #expect(run.order == [a])
    #expect(run.session.model.space(spaces[1])?.windows == [b])
    #expect(Set(run.session.concealer.concealed.keys) == [a])
    let saved = store.load(try #require(store.generation))
    #expect(saved.first { $0.record.identity == identity(b) }?.space == spaces[1])
    #expect(run.session.anchors[b] == nil)
    #expect(run.desk.tracker.name(of: b)?.nickname == nil)
  }

  @Test(arguments: [true, false])
  func quittingAfterSequentialClosesKeepsAllSpaces(terminationNotice: Bool) throws {
    let hints = [hint(a, space: ordinary), hint(b, space: spaces[1]), hint(c)]
    let store = try launch(hints)
    let run = Run(store: store)
    run.list([a, b, c])
    try run.pass()
    for remaining in [[b, c], [c], []] {
      run.list(remaining, alive: Set(remaining))
      run.list(remaining, alive: Set(remaining))
      try run.pass()
    }
    for _ in 0..<3 {
      elapsed.withLock { $0 += 2 }
      run.tick()
    }
    #expect(Set(store.load(try #require(store.generation)).map(\.id)) == Set(hints.map(\.id)))
    if terminationNotice { run.quitApps() }
    elapsed.withLock { $0 = 20 }
    if terminationNotice { run.tick() }
    run.desk.processStart = 20
    if !terminationNotice { run.tick() }
    run.list([c, b, a])
    try run.pass()
    for (id, hint) in zip([a, b, c], hints) {
      #expect(run.session.model.spaceID(containing: id) == hint.space)
    }
    #expect(Set(store.load(try #require(store.generation)).map(\.id)) == Set(hints.map(\.id)))
  }

  @Test(arguments: [true, false])
  func onlyConfirmedCloseRetiresAnObservedWindow(quit: Bool) throws {
    let store = try launch()
    let run = Run(store: store)
    run.list([a])
    try run.pass()
    if quit {
      run.quitApps()
    } else {
      run.list([], alive: [])
      try run.pass(complete: false)
      #expect(store.load(try #require(store.generation)).map(\.record.identity) == [identity(a)])
      run.list([], alive: [])
      run.tick()
      #expect(store.load(try #require(store.generation)).map(\.record.identity) == [identity(a)])
      elapsed.withLock { $0 = 20 }
      run.tick()
    }
    try run.pass()
    let records = store.load(try #require(store.generation))
    #expect(records.map(\.record.identity) == (quit ? [identity(a)] : []))
    #expect(run.session.model.spaceID(containing: a) == nil)
    #expect(run.desk.moves.isEmpty)
  }

  @Test func staggeredClosesWaitForTheirOwnDeadlines() throws {
    let store = try launch([hint(a), hint(b)])
    let run = Run(store: store)
    run.list([a, b])
    try run.pass()
    run.list([b], alive: [b])
    run.list([b], alive: [b])
    elapsed.withLock { $0 = 14 }
    run.list([], alive: [])
    run.list([], alive: [])
    elapsed.withLock { $0 = 15 }
    run.tick()
    #expect(store.load(try #require(store.generation)).map(\.record.identity) == [identity(b)])
    elapsed.withLock { $0 = 29 }
    run.tick()
    #expect(store.load(try #require(store.generation)).isEmpty)
  }

  @Test(arguments: [0, 14, 15], [false, true])
  func sameProcessReopenDoesNotClaimAClosingDocument(seconds: Int, unresolved: Bool) throws {
    let saved = hint(a)
    let store = try launch([saved])
    let run = Run(store: store)
    let peers = unresolved ? [d] : []
    run.list([a] + peers)
    try run.pass(evidence: { $0 == d ? .init(app: app) : identity($0) })
    #expect(run.order == (unresolved ? [] : [a]))
    run.list(peers, alive: Set(peers))
    run.list(peers, alive: Set(peers))
    try run.pass(evidence: { _ in .init(app: app) })
    elapsed.withLock { $0 = TimeInterval(seconds) }
    if seconds > 0 { run.tick() }

    run.list([b] + peers)
    func reopened(_ id: WindowID) -> SessionMatcher.Identity {
      id == b ? identity(a) : identity(id)
    }
    try run.pass(evidence: reopened)
    #expect(run.session.model.spaceID(containing: b) == ordinary)
    if seconds < 15 {
      let records = store.load(try #require(store.generation))
      #expect(records.filter { $0.record.identity == identity(a) }.map(\.id) == [saved.id])
      elapsed.withLock { $0 = 15 }
      run.tick()
    }
    try run.pass(evidence: reopened)
    #expect(run.session.model.spaceID(containing: b) == ordinary)
    let records = store.load(try #require(store.generation))
    #expect(!records.contains { $0.id == saved.id })
    #expect(records.filter { $0.record.identity == identity(a) }.map(\.space) == [ordinary])
  }

  @Test(arguments: [true, false])
  func reopenBeforeConfirmationOfANewlyObservedClose(quit: Bool) throws {
    let store = try launch()
    let run = Run(store: store)
    run.list([a])
    try run.pass()
    let token = try #require(store.generation)
    let saved = try #require(store.load(token).first)
    run.list([], alive: [])
    run.list([], alive: [])
    run.list([b])
    try run.pass(evidence: { _ in identity(a) })
    run.tick()
    if quit { run.quitApps() }
    elapsed.withLock { $0 = 15 }
    run.tick()
    try run.pass(evidence: { _ in identity(a) })
    let records = store.load(try #require(store.generation))
    #expect(records.map(\.record.identity) == [identity(a)])
    #expect((records.first?.id == saved.id) == quit)
  }

  @Test(arguments: [true, false])
  @MainActor func optOutDuringCollectionCannotMoveOrResave(clear: Bool) throws {
    let store = try launch([hint(a)])
    let run = Run(store: store)
    run.list([a])
    let preferences = SessionSandbox().resume(store)
    try run.pass(during: {
      if clear { preferences.clear() } else { preferences.setEnabled(false) }
    })
    #expect(preferences.error == nil)
    #expect(run.order.isEmpty)
    #expect(run.desk.moves.isEmpty)
    let other = try launch()
    #expect(other.load(try #require(other.generation)).isEmpty)
    try run.pass()
    #expect(run.collections == (clear ? 2 : 1))
    #expect(run.session.model.space(ordinary)?.windows == [a])
  }

  fileprivate enum Phase: CaseIterable {
    case eligibility, fullscreen, firstHide, lastHide, finalSave, refusedRollback
  }

  @Test(arguments: [true, false], Phase.allCases)
  @MainActor fileprivate func optOutRollsBackPlacement(clear: Bool, phase: Phase) throws {
    let store = try launch(stackHints([a, b]))
    let run = Run(store: store)
    run.list([a, b])
    let before = run.session.model
    let frames = run.desk.frames
    let token = try #require(store.generation)
    let preferences = SessionSandbox().resume(store)
    let invalidate = {
      if clear { preferences.clear() } else { preferences.setEnabled(false) }
      #expect(preferences.error == nil)
    }
    switch phase {
    case .eligibility, .fullscreen:
      if phase == .fullscreen { run.desk.unconcealable = [a, b] }
      run.desk.beforeEligibility = invalidate
    case .firstHide, .lastHide, .refusedRollback:
      let target = phase == .firstHide ? 1 : 2
      run.desk.onWrite = { [weak desk = run.desk] in
        guard let desk, desk.moves.count == target else { return }
        if phase == .refusedRollback { desk.refused = desk.moves.first }
        invalidate()
      }
    case .finalSave:
      run.desk.onPersist = { [weak desk = run.desk] in
        guard desk?.moves.count == 2 else { return }
        invalidate()
      }
    }
    _ = run.discovery.reconcile(session: &run.session, desktop: run.desk, rename: run.rename) { _ in
      .init(
        identities: Dictionary(
          uniqueKeysWithValues: run.desk.tracker.listed.map { (run.desk.key($0)!, identity($0)) }),
        completeApps: [app])
    }
    run.checkpoint()
    #expect(store.generation != token)
    #expect(run.session.model == before)
    #expect(run.session.anchors.isEmpty)
    #expect(run.desk.tracker.name(of: a)?.nickname == nil)
    #expect(run.order.isEmpty)
    #expect(run.desk.activated.isEmpty)
    let saved = try #require(run.desk.saved)
    let space = saved.spaces.first { $0.id == ordinary.rawValue }
    #expect(space?.windows.map(\.id) == [a, b])
    if phase == .eligibility || phase == .fullscreen { #expect(run.desk.moves.isEmpty) }
    if phase == .firstHide { #expect(Set(run.desk.moves).count == 1) }
    if phase == .refusedRollback {
      let stuck = try #require(run.desk.refused)
      #expect(run.session.concealer.concealed[stuck]?.restore == frames[stuck])
      #expect(saved.hidden.map(\.window.id) == [stuck])
      #expect(saved.hidden.first?.restore == frames[stuck])
    } else {
      #expect(run.desk.frames == frames)
      #expect(run.session.concealer.concealed.isEmpty)
      #expect(saved.hidden.isEmpty)
    }
    let other = try launch()
    #expect(clear ? store.generation != nil : store.generation == nil)
    #expect(other.load(try #require(other.generation)).isEmpty)
  }
}
