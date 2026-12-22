import BallastCore
import CoreGraphics
import Foundation
import Testing

private func w(_ pid: Int32, _ number: Int) -> WindowID { WindowID(pid: pid, number: number) }
private func key(_ id: WindowID) -> WindowKey {
  WindowKey(pid: id.pid, started: 1000, number: id.number)
}

/// Stack tiles of `id`'s windows, as the app arranges a Space.
private func tiles(_ model: SpaceModel, _ id: SpaceID) -> [WindowID] {
  let space = model.space(id)!
  let input = LayoutInput(
    bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), windows: space.windows,
    floating: space.floating)
  return StackLayout.arrange(input).tiles.map(\.window)
}

private let bundles: [Int32: String] = [1: "com.apple.mail", 2: "com.apple.calculator"]

private let builtIn = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982))
private let right = DisplayDescriptor(
  id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1512, y: 0, width: 2560, height: 1440))
private let left = DisplayDescriptor(
  id: 21, isBuiltIn: false, frame: DisplayFrame(x: -2560, y: 0, width: 2560, height: 1440))

/// Laptop, docked, desk and two externals: every setup, in a cycle that returns to the start.
private let cycle: [[DisplayDescriptor]] = [
  [builtIn], [right, builtIn], [right], [right, left], [builtIn],
]

private func configured() -> Configuration {
  var config = Configuration.defaults
  let s = config.spaceOrder
  config.appRules = [
    .init(bundleID: "com.apple.mail", space: s[1].rawValue, policy: .tile),
    .init(bundleID: "com.apple.calculator", space: s[2].rawValue, policy: .float),
    .init(bundleID: "com.apple.finder", policy: .ignore),
  ]
  return config
}

struct AdoptionRulesTests {
  @Test(arguments: ["", "New Tab", "Jira", "Unmatched"])
  func onlyTheFirstChangeCanOverrideTheDefault(_ title: String) {
    var config = configured()
    let spaces = config.spaceOrder
    let id = w(1, 1)
    config.appRules.append(
      .init(
        bundleID: "com.apple.mail", space: spaces[2].rawValue, policy: .float,
        match: .init(field: .title, comparison: .contains, value: "Jira")))
    var model = SpaceModel(configuration: config)
    var rules = FirstTitleRules()
    let decision = rules.opening(
      id, config: config, bundleID: "com.apple.mail", resizable: true,
      title: title, identifier: nil, home: spaces[0])
    model.adopt(id, as: decision)
    #expect(rules.contains(id) == (title != "Jira"))
    let miss = title == "Unmatched"
    _ = rules.changed(id, title: miss ? "Inbox" : "Jira board", model: &model)
    #expect(rules.changed(id, title: "Jira again", model: &model) == nil)
    #expect(model.spaceID(containing: id) == (miss ? spaces[1] : spaces[2]))
    #expect(model.space(spaces[2])?.floating.contains(id) == !miss)
    _ = rules.opening(
      w(2, 1), config: config, bundleID: "com.apple.calculator", resizable: true,
      title: nil, identifier: nil, home: spaces[0])
    #expect(rules.isEmpty)
  }

  enum NativeHost: CaseIterable { case original, switched, replaced }

  @Test(arguments: NativeHost.allCases, [false, true])
  func onlyTheOpeningNativeHostCanApplyTheFirstTitle(_ outcome: NativeHost, gap: Bool) throws {
    var config = Configuration.defaults
    let home = config.spaceOrder[0]
    let destination = config.spaceOrder[2]
    config.appRules = [
      .init(
        bundleID: "editor", space: destination.rawValue, policy: .float,
        match: .init(field: .title, comparison: .contains, value: "Jira"))
    ]
    let a = w(1, 1)
    let b = w(1, 2)
    var routes = NativeTabRouting<Int>(pid: a.pid)
    var rules = FirstTitleRules()
    var model = SpaceModel(configuration: config)
    let opening = routes.reconcile(listed: [a], alive: [a]) { _ in 1 }
    let decision = rules.opening(
      a, config: config, bundleID: "editor", resizable: true,
      title: "New Tab", identifier: nil, home: home)
    routes.updateTitle("New Tab", of: a)
    rules.reconcile(opening, decisions: [a: decision])
    model.adopt(a, as: decision)

    if gap {
      _ = routes.reconcile(listed: nil, alive: nil) { _ in nil }
      let accepted = routes.updateTitle("Jira board", of: a)
      #expect(!accepted)
    }
    let host = outcome == .switched ? b : a
    let change = routes.reconcile(
      listed: [host], alive: [a, host], replaced: outcome == .replaced ? [a] : []
    ) { _ in 1 }
    rules.reconcile(change, decisions: [:])
    try #require(routes.tile(for: host) == a)
    let changed = routes.updateTitle("Jira board", of: host)
    try #require(changed)
    _ = rules.changed(a, title: routes.title(of: a), model: &model)
    #expect(model.spaceID(containing: a) == (outcome == .original ? destination : home))
    #expect(model.space(destination)?.floating.contains(a) == (outcome == .original))

    guard outcome == .switched else { return }
    let split = routes.reconcile(listed: [a, b], alive: [a, b]) { $0 == a ? 1 : nil }
    let detached = try #require(split.delta.added.first)
    let next = rules.opening(
      detached, config: config, bundleID: "editor", resizable: true,
      title: nil, identifier: nil, home: home)
    rules.reconcile(split, decisions: [detached: next])
    model.adopt(detached, as: next)
    #expect(rules.changed(detached, title: "Jira board", model: &model) == nil)
    #expect(model.spaceID(containing: detached) == home)
  }

  @Test func aRuleNamesTheSpaceAndPolicyAndNothingElseChangesTheDefault() {
    let config = configured()
    let s = config.spaceOrder
    #expect(
      config.adoption(of: "com.apple.mail", resizable: true) == .place(space: s[1], floating: false)
    )
    #expect(
      config.adoption(of: "com.apple.calculator", resizable: true)
        == .place(space: s[2], floating: true))
    #expect(config.adoption(of: "com.apple.finder", resizable: true) == .attach)
    #expect(
      config.adoption(of: "org.example.none", resizable: true)
        == .place(space: nil, floating: false))
    #expect(config.adoption(of: nil, resizable: true) == .place(space: nil, floating: false))
  }

  @Test func aMatchedRuleBeatsTheBundleRuleAndIsCaseInsensitive() {
    var config = Configuration.defaults
    config.appRules = [
      .init(bundleID: "app", policy: .tile),
      .init(
        bundleID: "app", policy: .ignore,
        match: .init(field: .title, comparison: .startsWith, value: "PREVIEW")),
      .init(
        bundleID: "app", policy: .float,
        match: .init(field: .identifier, comparison: .equals, value: "")),
    ]
    #expect(config.adoption(of: "app", resizable: true, title: "preview 1") == .attach)
    #expect(config.attaches("app", title: "Preview"))
    #expect(
      config.adoption(of: "app", resizable: true, title: "x", identifier: "")
        == .place(space: nil, floating: false))
    #expect(!config.validate().isEmpty)
    #expect(config.rule(for: "other", title: "preview") == nil)
  }

  @Test(arguments: Configuration.AppRule.Match.Comparison.allCases)
  func matchingIdentityAndPreviewShareCaseFolding(
    comparison: Configuration.AppRule.Match.Comparison
  ) {
    func rule(_ value: String) -> Configuration.AppRule {
      .init(
        bundleID: "app", policy: .ignore,
        match: .init(field: .title, comparison: comparison, value: value))
    }
    for (title, pattern, matches) in [
      ("Inbox", "inbox", true), ("İstanbul", "i\u{307}stanbul", true),
      ("İstanbul", "istanbul", false), ("Straße", "STRASSE", true),
    ] {
      var config = Configuration.defaults
      let draft = rule(pattern)
      #expect(config.wouldApply(draft, title: title, identifier: nil) == matches)
      config.setRule(draft)
      #expect(config.attaches("app", title: title) == matches)
      #expect((draft.id == rule(title).id) == matches)
      #expect(config.wouldApply(rule(title), title: pattern, identifier: nil) == matches)
    }
  }

  @Test(arguments: Configuration.AppRule.Match.Comparison.allCases)
  func caseExpansionRespectsMatchBoundariesAndDuplicateRules(
    comparison: Configuration.AppRule.Match.Comparison
  ) {
    func rule(_ value: String) -> Configuration.AppRule {
      .init(
        bundleID: "app", policy: .ignore,
        match: .init(field: .identifier, comparison: comparison, value: value))
    }
    var config = Configuration.defaults
    config.appRules = [rule("STRASSE")]
    let prefix = comparison == .startsWith || comparison == .contains
    let suffix = comparison == .endsWith || comparison == .contains
    #expect(config.attaches("app", identifier: "Straße 1") == prefix)
    #expect(config.attaches("app", identifier: "1 Straße") == suffix)
    config.appRules.append(rule("Straße"))
    #expect(config.validate().map(\.path) == ["appRules[1].bundleID"])
  }

  @Test func rulesAreKeyedByBundleAndMatchAndOldConfigsDecode() throws {
    var config = Configuration.defaults
    let m = Configuration.AppRule.Match(field: .title, comparison: .contains, value: "Log")
    config.setRule(.init(bundleID: "a", policy: .tile))
    config.setRule(.init(bundleID: "a", policy: .float, match: m))
    config.setRule(
      .init(
        bundleID: "a", policy: .ignore,
        match: .init(field: .title, comparison: .contains, value: "LOG")))
    #expect(config.appRules.count == 2)
    #expect(config.attaches("a", title: "Build Log — Project"))
    #expect(try Configuration.parse(config.encoded()) == config)
    config.appRules.append(.init(bundleID: "a", policy: .tile, match: m))
    #expect(!config.validate().isEmpty)
    try config.editRule(config.appRules[1].id, .remove)
    #expect(config.appRules.count == 1)
    let old = try JSONDecoder().decode(
      Configuration.AppRule.self, from: Data(#"{"bundleID":"a","policy":"tile"}"#.utf8))
    #expect(old.match == nil)
  }

  @Test func draftPreviewFollowsPriorityAndLeavesConfigUntouched() {
    var config = Configuration.defaults
    config.setRule(
      .init(
        bundleID: "a", policy: .ignore,
        match: .init(field: .title, comparison: .contains, value: "log")))
    let before = config
    let fallback = Configuration.AppRule(bundleID: "a", policy: .float)
    let later = Configuration.AppRule(
      bundleID: "a", policy: .tile,
      match: .init(field: .title, comparison: .contains, value: "LOG"))
    let empty = Configuration.AppRule(
      bundleID: "a", policy: .tile, match: .init(field: .title, comparison: .equals, value: ""))
    #expect(!config.wouldApply(fallback, title: "Build Log", identifier: nil))
    #expect(config.wouldApply(fallback, title: "Main", identifier: nil))
    #expect(config.wouldApply(later, title: "Build Log", identifier: nil))
    let identifier = Configuration.AppRule(
      bundleID: "a", policy: .tile,
      match: .init(field: .identifier, comparison: .startsWith, value: "edit"))
    #expect(!config.wouldApply(identifier, title: "Build Log", identifier: "Editor"))
    #expect(config.wouldApply(identifier, title: "Main", identifier: "Editor"))
    #expect(!config.wouldApply(identifier, title: "Main", identifier: nil))
    #expect(!config.wouldApply(empty, title: "", identifier: nil))
    #expect(config == before)
  }

  @Test func specificRulesOverrideIgnoreInListOrder() {
    var config = configured()
    let app = "com.apple.finder"
    config.setRule(
      .init(
        bundleID: app, policy: .float,
        match: .init(field: .identifier, comparison: .equals, value: "browser")))
    config.setRule(
      .init(
        bundleID: app, policy: .tile,
        match: .init(field: .title, comparison: .endsWith, value: "Projects")))
    #expect(config.rule(for: app, title: "My projects", identifier: "Browser")?.policy == .float)
    #expect(config.rule(for: app, title: "My projects")?.policy == .tile)
    #expect(config.attaches(app, title: "Projects Archive"))
  }

  @Test(arguments: [1, 2] as [Int32])
  func newWindowWithoutARuleJoinsTheRunningLayout(pid: Int32) throws {
    let config = Configuration.defaults
    var model = SpaceModel(configuration: config)
    let space = model.spaceOrder[1]
    model.focusSpace(space)
    let existing = w(1, 1)
    let opened = w(pid, 2)
    model.adopt(existing)
    let adopted = model.adopt(opened, as: config.adoption(of: nil, resizable: true))
    try #require(adopted)
    let shown = try #require(model.space(space))
    let input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), windows: shown.windows,
      floating: shown.floating)
    let tiles = StackLayout.arrange(input).tiles
    try #require(tiles.map(\.window) == [existing, opened])
    #expect(!tiles[0].frame.intersects(tiles[1].frame))
  }

  @Test func aWindowThatCannotBeResizedNeverTilesButIgnoreStillAttaches() {
    let config = configured()
    let s = config.spaceOrder
    #expect(
      config.adoption(of: "com.apple.mail", resizable: false) == .place(space: s[1], floating: true)
    )
    #expect(config.adoption(of: nil, resizable: false) == .place(space: nil, floating: true))
    #expect(config.adoption(of: "com.apple.finder", resizable: false) == .attach)
  }

  @Test func ignoredWindowsAttachToTheFocusedSpaceWithoutBecomingMembers() {
    let config = configured()
    var model = SpaceModel(configuration: config)
    let focused = model.focusedSpace
    let adopted = model.adopt(w(1, 1), as: config.adoption(of: "com.apple.finder", resizable: true))
    #expect(adopted)
    #expect(model.spaceID(containing: w(1, 1)) == focused && model.isAttached(w(1, 1)))
    #expect(model.spaces.allSatisfy { $0.windows.isEmpty && $0.recency.isEmpty })
    #expect(model.space(focused)?.attached == [w(1, 1)])
  }

  @Test func ignoreAttachesNewReusedAndClosedIdentities() {
    let config = configured()
    let model = SpaceModel(configuration: config)
    let member = key(w(1, 1))
    let pending = key(w(1, 2))
    var saved = RecoveryState()
    saved.spaces = [.init(id: model.spaceOrder[1].rawValue, windows: [member])]
    saved.hidden = [.init(window: pending, restore: .zero)]
    var recovery = Recovery(saved)
    func listing(_ key: WindowKey) -> Adoption {
      recovery.listingDecision(for: key) {
        config.adoption(of: "com.apple.finder", resizable: true)
      }
    }
    #expect(listing(member) == .place(space: model.spaceOrder[1], floating: false))
    #expect(listing(pending) == .attach)
    #expect(listing(key(w(1, 3))) == .attach)
    #expect(
      listing(WindowKey(pid: member.pid, started: 2000, number: member.number)) == .attach)
    recovery.prune(started: { _ in member.started }, alive: [])
    #expect(listing(member) == .attach)
  }

  @Test func onlyNewWindowsFollowTheRuleAfterAManualMoveAndEverySetupChange() {
    let config = configured()
    let s = config.spaceOrder
    var model = SpaceModel(configuration: config)
    let mail = config.adoption(of: "com.apple.mail", resizable: true)
    model.adopt(w(1, 1), as: mail)
    model.adopt(w(1, 2), as: mail)
    #expect(model.space(s[1])?.windows == [w(1, 1), w(1, 2)])

    model.move(w(1, 2), to: s[3])
    var tracker = SetupTracker()
    for displays in cycle {
      tracker.displaysChanged(displays, model: model, saved: config.mappings)
      #expect(model.space(s[1])?.windows == [w(1, 1)])
      #expect(model.space(s[3])?.windows == [w(1, 2)])
    }

    model.adopt(w(1, 3), as: mail)
    #expect(model.space(s[1])?.windows == [w(1, 1), w(1, 3)])
    #expect(model.space(s[3])?.windows == [w(1, 2)])
  }

  @Test func floatingWindowsFollowTheirSpaceWithoutTakingATile() {
    let config = configured()
    let s = config.spaceOrder
    var model = SpaceModel(configuration: config)
    let calculator = config.adoption(of: "com.apple.calculator", resizable: true)
    model.adopt(w(1, 1), as: config.adoption(of: nil, resizable: true))
    model.adopt(w(2, 1), as: calculator)
    model.adopt(w(1, 2), into: s[2])
    #expect(model.space(s[2])?.floating == [w(2, 1)])

    model.move(w(2, 1), to: s[0])
    let space = model.space(s[0])!
    #expect(space.windows == [w(1, 1), w(2, 1)])
    #expect(space.floating == [w(2, 1)])
    let input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), windows: space.windows,
      floating: space.floating)
    #expect(StackLayout.arrange(input).tiles.map(\.window) == [w(1, 1)])
    #expect(GridLayout.arrange(input).tiles.map(\.window) == [w(1, 1)])
    #expect(StackLayout.arrange(input).floats.map(\.window) == [w(2, 1)])
  }

  @Test func renamingASpaceKeepsItsRuleValid() throws {
    var config = configured()
    let s = config.spaceOrder
    try config.renameSpace(s[1], to: "Mail")
    #expect(config.validate().isEmpty)
    #expect(
      config.adoption(of: "com.apple.mail", resizable: true) == .place(space: s[1], floating: false)
    )
    var model = SpaceModel(configuration: config)
    model.adopt(w(1, 1), as: config.adoption(of: "com.apple.mail", resizable: true))
    #expect(model.space(s[1])?.name == "Mail")
    #expect(model.space(s[1])?.windows == [w(1, 1)])
    #expect(try Configuration.parse(config.encoded()) == config)
  }

  @Test func aRuleForAMissingSpaceFallsBackToTheFocusedSpace() {
    let gone = configured().adoption(of: "com.apple.mail", resizable: true)
    var model = SpaceModel(configuration: Configuration(spaces: [.init(id: 1, name: "Only")]))
    let adopted = model.adopt(w(1, 1), as: gone)
    #expect(adopted)
    #expect(model.space(model.focusedSpace)?.windows == [w(1, 1)])
  }

  @Test func rulesAreEditedByBundleIdentifier() throws {
    var config = Configuration.defaults
    config.setRule(.init(bundleID: "com.apple.mail", policy: .float))
    config.setRule(.init(bundleID: "com.apple.mail", space: 3, policy: .tile))
    #expect(config.appRules == [.init(bundleID: "com.apple.mail", space: 3, policy: .tile)])
    #expect(config.validate().isEmpty)
    try config.editRule(config.appRules[0].id, .remove)
    #expect(config.appRules.isEmpty)
  }

  @Test func recoveryKeepsManualFloatsMovesAndOrderOverTheRules() throws {
    let config = configured()
    let s = config.spaceOrder
    let (mail, mail2, fixedMail, calc, plain) = (w(1, 1), w(1, 2), w(1, 3), w(2, 1), w(3, 1))
    func decide(_ id: WindowID) -> Adoption {
      config.adoption(of: bundles[id.pid], resizable: id != fixedMail)
    }
    var model = SpaceModel(configuration: config)
    for id in [mail, mail2, fixedMail, calc, plain] { model.adopt(id, as: decide(id)) }
    model.setFloating(calc, false)  // tiled by hand despite its Float rule
    model.setFloating(plain, true)
    model.move(plain, to: s[1], at: 1)
    model.move(mail2, to: s[2])
    let expected = model
    #expect(expected.space(s[1])?.windows == [mail, plain, fixedMail])
    #expect(expected.space(s[1])?.floating == [plain, fixedMail])
    #expect(expected.space(s[2])?.windows == [calc, mail2])
    #expect(expected.space(s[2])?.floating == [])

    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try store.save(RecoveryState(model: model, shown: s[0], concealer: Concealer(), key: key))

    // Relaunch or regrant: the same live windows are listed again, in reverse.
    var recovery = Recovery(try store.load())
    var relaunched = SpaceModel(configuration: config)
    for id in [plain, calc, fixedMail, mail2, mail] {
      #expect(
        recovery.place(
          id, key: key(id), floating: decide(id).floating, resizable: id != fixedMail,
          in: &relaunched))
    }
    for space in [s[1], s[2]] {
      #expect(relaunched.space(space)?.windows == expected.space(space)?.windows)
      #expect(relaunched.space(space)?.floating == expected.space(space)?.floating)
    }
    #expect(tiles(relaunched, s[1]) == [mail])
    #expect(tiles(relaunched, s[2]) == [calc, mail2])
  }

  @Test func olderRecoveryFilesFallBackToTheRuleFloatButKeepTheSavedSpace() throws {
    let config = configured()
    let s = config.spaceOrder
    let (mail, fixedMail, calc, plain, newcomer) = (w(1, 1), w(1, 3), w(2, 1), w(3, 1), w(3, 2))
    func entry(_ id: WindowID) -> String {
      #"{"number":\#(id.number),"pid":\#(id.pid),"started":1000}"#
    }
    // As ballast#hctz wrote it: order and hides, no float lists. Every window sits on Space
    // One, though Mail's and Calculator's rules name other Spaces.
    let json = """
      {"hidden":[{"minimized":false,"parked":[[1500,0],[800,600]],\
      "restore":[[100,100],[800,600]],"window":\(entry(calc))}],"shown":\(s[0].rawValue),\
      "spaces":[{"id":\(s[0].rawValue),"windows":[\(entry(mail)),\(entry(calc)),\
      \(entry(fixedMail)),\(entry(plain))]}]}
      """
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try Data(json.utf8).write(to: store.url)

    var recovery = Recovery(try store.load())
    #expect(recovery.leftover.hidden.map(\.window) == [key(calc)])
    var model = SpaceModel(configuration: config)
    model.adopt(newcomer, into: s[3], floating: true)
    for id in [plain, fixedMail, calc, mail] {
      let decision = recovery.listingDecision(for: key(id)) {
        config.adoption(of: bundles[id.pid], resizable: id != fixedMail)
      }
      #expect(
        recovery.adopt(id, key: key(id), as: decision, resizable: id != fixedMail, in: &model))
    }
    #expect(model.space(s[0])?.windows == [mail, calc, fixedMail, plain])
    #expect(model.space(s[0])?.floating == [calc, fixedMail])
    #expect(model.space(s[3])?.windows == [newcomer])
    #expect(model.space(s[3])?.floating == [newcomer])
    #expect(tiles(model, s[0]) == [mail, plain])
    #expect(recovery.leftover.hidden.map(\.window) == [key(calc)])
  }

  @Test func immersiveRuleAdoptsFloatingAndValidatesAppWide() throws {
    var config = configured()
    config.appRules.append(.init(bundleID: "game", policy: .immersive))
    #expect(config.validate().isEmpty)
    #expect(config.adoption(of: "game", resizable: true) == .place(space: nil, floating: true))
    let data = try JSONEncoder().encode(config)
    #expect(String(decoding: data, as: UTF8.self).contains(#""immersive""#))
    #expect(try Configuration.parse(data) == config)

    let space = config.spaceOrder[0].rawValue
    for bad in [
      Configuration.AppRule(bundleID: "g2", space: space, policy: .immersive),
      Configuration.AppRule(
        bundleID: "g3", policy: .immersive,
        match: .init(field: .title, comparison: .contains, value: "x")),
    ] {
      var invalid = configured()
      invalid.appRules.append(bad)
      #expect(invalid.validate().count == 1)
    }

    config.appRules.append(
      .init(
        bundleID: "com.apple.mail", policy: .tile,
        match: .init(field: .title, comparison: .contains, value: "x")))
    let windowRule = config.appRules.last!.id
    #expect(throws: ConfigurationError.self) {
      try config.editRule(windowRule, .policy(.immersive))
    }
    let mail = config.appRules.first { $0.bundleID == "com.apple.mail" && $0.match == nil }!.id
    try config.editRule(mail, .policy(.immersive))
    #expect(config.appRules.first { $0.id == mail }?.space == nil)
  }
}
