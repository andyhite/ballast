import BallastCore
import Testing

@Suite struct TutorialTests {
  /// Does every lesson with its taught action, as pressing each lesson's key would.
  @Test func eachLessonsActionCompletesIt() {
    var tutorial = Tutorial()
    for lesson in Tutorial.Lesson.allCases {
      #expect(tutorial.lesson == lesson)
      let changed = tutorial.perform(lesson.action)
      #expect(changed)
    }
    #expect(tutorial.isComplete)
    #expect(tutorial.skipped.isEmpty)
    #expect(tutorial.model.space(tutorial.model.focusedSpace)?.name == "Chat")
  }

  /// The preview's buttons and a Space's own key reach each goal as well.
  @Test func otherWaysToReachTheGoalCountToo() {
    var tutorial = Tutorial()
    let chat = tutorial.model.spaceOrder[1]
    tutorial.perform(.showSpaceAt(1))
    #expect(tutorial.model.focusedSpace == chat)
    #expect(tutorial.lesson == .changeLayout)
    tutorial.perform(.setFocusedLayout(.grid))
    #expect(tutorial.lesson == .focusWindow)
    let other = tutorial.model.space(chat)!.windows.last!
    tutorial.perform(.focusWindow(other))
    #expect(tutorial.lesson == .moveWindow)
    tutorial.perform(.reorder(other, to: 0))
    #expect(tutorial.model.space(chat)!.windows.first == other)
    #expect(tutorial.isComplete)
  }

  @Test func actionsOffTheLessonChangeTheSampleButDoNotAdvance() {
    var tutorial = Tutorial()
    let focused = tutorial.perform(.focusNext)
    #expect(focused)
    #expect(tutorial.lesson == .switchSpace)
    // Nothing to show before the first Space: no change, no progress.
    let edge = tutorial.perform(.showSpaceBefore)
    #expect(!edge)
    #expect(tutorial.lesson == .switchSpace)
  }

  @Test func skipMovesOnWithoutTouchingTheSample() {
    var tutorial = Tutorial()
    let sample = tutorial.model
    tutorial.skipLesson()
    #expect(tutorial.lesson == .changeLayout)
    #expect(tutorial.skipped == [.switchSpace])
    #expect(tutorial.model == sample)
    for _ in 0..<5 { tutorial.skipLesson() }
    #expect(tutorial.isComplete)
    #expect(tutorial.skipped == Set(Tutorial.Lesson.allCases))
  }

  @Test func replayStartsOverOnAFreshSample() {
    var tutorial = Tutorial()
    for lesson in Tutorial.Lesson.allCases { tutorial.perform(lesson.action) }
    #expect(tutorial.isComplete)
    tutorial.replay()
    #expect(tutorial == Tutorial())
    #expect(tutorial.lesson == .switchSpace)
    #expect(tutorial.layout == .stack)
  }

  @Test func showsTheUsersOwnShortcutsAndNoneForUnbound() throws {
    var config = Configuration.defaults
    config.shortcuts = [
      .init(action: "focus-space-next", keys: "ctrl+cmd+l"),
      .init(action: "cycle-layout", keys: "ctrl+opt+space"),
    ]
    #expect(Tutorial.shortcut(for: .switchSpace, in: config.shortcuts) == KeyCombo("ctrl+cmd+l"))
    #expect(Tutorial.shortcut(for: .focusWindow, in: config.shortcuts) == nil)
    for lesson in Tutorial.Lesson.allCases { #expect(!lesson.alternative.isEmpty) }

    // The customized key drives the sample; the default it replaced does nothing.
    let custom = try #require(KeyCombo("ctrl+cmd+l"))
    #expect(Tutorial.action(for: custom, in: config) == .showSpaceAfter)
    let old = try #require(KeyCombo("ctrl+opt+cmd+right"))
    #expect(Tutorial.action(for: old, in: config) == nil)
  }

  /// The guide and the sample's keys follow the registry: the previous key while another app
  /// holds the chosen one, none once no key works, and the chosen key once it registers.
  @Test func guideNamesTheKeyThatWorksWhenAnotherAppHoldsTheChosenOne() throws {
    let os = FakeRegistrar()
    var registry = HotKeyRegistry<Int>()
    var config = Configuration.defaults
    let old = try #require(KeyCombo("ctrl+cmd+l"))
    let wanted = try #require(KeyCombo("ctrl+opt+x"))
    func register() -> [ShortcutConflict] {
      let keys = config.shortcuts.map { ($0.action, KeyCombo($0.keys)!) }
      let refused = registry.update(
        Dictionary(uniqueKeysWithValues: keys), register: os.register, unregister: os.unregister)
      return registry.conflicts(refused)
    }
    func prompt(_ conflicts: [ShortcutConflict]) -> String {
      Tutorial.keyPrompt(
        for: .switchSpace, title: "Next Space", in: config.shortcuts, conflicts: conflicts)
    }
    func key(_ conflicts: [ShortcutConflict]) -> KeyCombo? {
      Tutorial.shortcut(for: .switchSpace, in: config.shortcuts, conflicts: conflicts)
    }
    config.shortcuts = [.init(action: "focus-space-next", keys: "ctrl+cmd+l")]
    #expect(register().isEmpty)

    // Another app holds the new key: the guide and the sample use the key that still fires.
    os.taken = [wanted]
    config.shortcuts = [.init(action: "focus-space-next", keys: "ctrl+opt+x")]
    var conflicts = register()
    #expect(registry.bindings["focus-space-next"] == old)
    #expect(key(conflicts) == registry.bindings["focus-space-next"])
    #expect(
      prompt(conflicts)
        == "Press ⌃⌘L (Next Space). ⌃⌥X is used by macOS or another app; ⌃⌘L still works.")
    #expect(Tutorial.action(for: old, in: config, conflicts: conflicts) == .showSpaceAfter)
    #expect(Tutorial.action(for: wanted, in: config, conflicts: conflicts) == nil)

    // The tutorial turning Ballast's keys off is no conflict; the old key comes back after.
    registry.removeAll(unregister: os.unregister)
    #expect(register() == conflicts)
    #expect(registry.bindings["focus-space-next"] == old)

    // Another action takes the old key: nothing runs this one, and the guide says so.
    config.shortcuts.append(.init(action: "cycle-layout", keys: "ctrl+cmd+l"))
    conflicts = register()
    #expect(registry.bindings["focus-space-next"] == nil)
    #expect(key(conflicts) == nil)
    #expect(
      prompt(conflicts)
        == "Next Space has no working shortcut: ⌃⌥X is used by macOS or another app. Set "
        + "another in Settings, or use the way below.")
    #expect(Tutorial.action(for: old, in: config, conflicts: conflicts) != .showSpaceAfter)

    // Once the other app lets go, the chosen key works and is the only one named.
    os.taken = []
    config.shortcuts.removeLast()
    conflicts = register()
    #expect(conflicts.isEmpty)
    #expect(key(conflicts) == registry.bindings["focus-space-next"])
    #expect(prompt(conflicts) == "Press ⌃⌥X (Next Space).")
    #expect(Tutorial.action(for: wanted, in: config, conflicts: conflicts) == .showSpaceAfter)

    // A conflict reported for a key the user has since changed no longer applies.
    let stale = [ShortcutConflict(action: "focus-space-next", requested: old, effective: nil)]
    #expect(key(stale) == wanted)
  }

  @Test func configuredSpaceKeysMapToSampleSpacesByPosition() throws {
    var config = Configuration.defaults
    config.shortcuts = ShortcutAction.defaults(spaces: config.spaces)
    try #require(config.spaces.count > 1)
    let second = try #require(KeyCombo("ctrl+opt+2"))
    #expect(Tutorial.action(for: second, in: config) == .showSpaceAt(1))
    // Sending to a configured Space has no sample counterpart.
    let send = try #require(KeyCombo("ctrl+opt+shift+1"))
    #expect(Tutorial.action(for: send, in: config) == nil)
  }

  /// Actions naming a Space by ID, saving or acting on real windows never touch the sample,
  /// even when the ID happens to match a sample Space's.
  @Test func actionsBeyondTheSampleDoNothing() {
    var tutorial = Tutorial()
    let start = tutorial
    let id = tutorial.model.spaceOrder[1]
    for action: WindowAction in [
      .showSpace(id), .send(to: id, follow: true), .setLayout(.grid, for: id),
      .saveLayout(id), .saveFocusedLayout, .tile, .showAll,
    ] {
      let changed = tutorial.perform(action)
      #expect(!changed)
    }
    #expect(tutorial == start)
  }

  @Test func arrangementPlacesEveryWindowOfTheShownSpace() {
    var tutorial = Tutorial()
    for layout in LayoutName.all {
      tutorial.perform(.setFocusedLayout(layout))
      let shown = tutorial.arrangement
      let placed = Set((shown.tiles + shown.floats).map(\.window) + shown.overflow)
      #expect(placed == Set(tutorial.model.space(tutorial.model.focusedSpace)!.windows))
      #expect(shown.tiles.allSatisfy { Tutorial.screen.contains($0.frame) })
    }
  }
}
