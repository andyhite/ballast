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
