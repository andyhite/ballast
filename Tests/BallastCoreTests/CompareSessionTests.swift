import BallastCore
import CoreGraphics
import Testing

@Suite struct CompareSessionTests {
  private let fixture = SpaceTransitionTests()
  private let first = WindowID(pid: 10, number: 1)
  private let sibling = WindowID(pid: 10, number: 2)
  private let hidden = WindowID(pid: 20, number: 1)
  private let remote = WindowID(pid: 30, number: 1)

  private func desktop() throws -> (SpaceSession, LayoutInput) {
    let (spaces, desktop) = try fixture.start()
    let input = LayoutInput(
      bounds: desktop.screens[0].visible, windows: [first, sibling], frames: desktop.client.frames)
    return (spaces, input)
  }

  @Test func sameAppAndSpaceKeepOrderFloatFramesAndSizing() throws {
    var (spaces, input) = try desktop()
    spaces.model.setFloating(sibling, true)
    let key = LayoutKey(space: fixture.one, screen: 1)
    spaces.layoutStates[key] = SpaceLayoutState(layout: .stack, primaryRatio: 0.71)
    let before = spaces
    let frames = input.frames
    var compare = CompareSession()
    try compare.start(focused: first, in: spaces, input: input)
    guard case .picking(let home, let picker) = compare.phase else {
      Issue.record("Expected the picker")
      return
    }
    #expect(home.window == first)
    #expect(picker.right == CGRect(x: 500, y: 0, width: 500, height: 800))
    input.frames[first] = picker.left
    input.minimums[sibling] = CGSize(width: 420, height: 200)
    compare = try compare.selecting(sibling, in: spaces, input: input)
    #expect(compare.reservedSource == nil)
    compare.resize(by: 900)
    guard case .active(let left, let right, let split) = compare.phase else {
      Issue.record("Expected both windows")
      return
    }
    #expect(split.left.width == 580 && split.right.width == 420)
    #expect(left == home)
    #expect(left.frame == frames[first])
    #expect(right.frame == frames[sibling])
    #expect(right.visible && right.space.floating == [sibling])
    #expect(right.space.windows == [first, sibling])
    #expect(right.layout == before.layoutStates[key])
    #expect(compare.end(.activated(first), in: spaces.model) == nil)
    #expect(compare.end(.activated(sibling), in: spaces.model) == nil)
    let dismissal = compare.end(.dismiss, in: spaces.model)
    let plan = try #require(dismissal)
    #expect(plan.activate == first)
    #expect(plan.original == home && plan.borrowed == right)
    #expect(compare.phase == .returning(plan))
    #expect(compare.end(.dismiss, in: spaces.model) == nil)
    compare.returned()
    #expect(compare.phase == .idle)
    #expect(spaces.model == before.model)
    #expect(spaces.setup == before.setup)
    #expect(spaces.layoutStates == before.layoutStates)
    try compare.start(focused: first, in: spaces, input: input)
    compare = try compare.selecting(sibling, in: spaces, input: input)
    guard case .active(_, _, let fresh) = compare.phase else {
      Issue.record("Expected a new pair")
      return
    }
    #expect(fresh.left.width == 500)
  }

  @Test func hiddenPartnerReturnsToLogicalFrameWithoutShowingItsSpace() throws {
    let (spaces, input) = try desktop()
    let restore = try #require(spaces.concealer.concealed[hidden]?.restore)
    #expect(restore != input.frames[hidden])
    var compare = CompareSession()
    try compare.start(focused: first, in: spaces, input: input)
    compare = try compare.selecting(hidden, in: spaces, input: input)
    #expect(compare.reservedSource == nil)
    let navigation = compare.end(.navigate(fixture.three), in: spaces.model)
    let plan = try #require(navigation)
    let partner = try #require(plan.borrowed)
    #expect(!partner.visible && partner.space.id == fixture.two)
    #expect(partner.frame == restore)
    #expect(plan.activate == nil && plan.exit == .navigate(fixture.three))
    #expect(!spaces.isShown(fixture.two))
    #expect(spaces.model.focusTarget == first)
  }

  @Test func onlyVisibleRemotePartnerReservesItsExactSource() throws {
    var (spaces, input) = try desktop()
    let source = CGRect(x: 1100.5, y: 71, width: 651, height: 422)
    input.frames[remote] = source
    var picker = CompareSession()
    try picker.start(focused: first, in: spaces, input: input)
    #expect(picker.reservedSource == nil)
    var pair = try picker.selecting(remote, in: spaces, input: input)
    pair.resize(by: -250)
    #expect(pair.reservedSource == WindowFrame(remote, source))
    let activation = pair.end(.activated(sibling), in: spaces.model)
    let plan = try #require(activation)
    #expect(plan.borrowed?.screen == 20 && plan.borrowed?.frame == source)
    #expect(plan.exit == .activated(sibling) && plan.activate == nil)
    #expect(pair.reservedSource == nil)
    let invisible = try picker.selecting(remote, in: spaces, input: input, hidden: true)
    #expect(invisible.reservedSource == nil)
    spaces.overflowed.insert(remote)
    let overflow = try picker.selecting(remote, in: spaces, input: input)
    #expect(overflow.reservedSource == nil)
  }

  @Test func aFixedStarterStaysFixedWhenThePickerBecomesAWindow() throws {
    let (spaces, input) = try desktop()
    var compare = CompareSession()
    try compare.start(focused: first, in: spaces, input: input, fixed: [first])
    compare = try compare.selecting(sibling, in: spaces, input: input)
    compare.resize(by: -100)
    guard case .active(_, _, let split) = compare.phase else {
      Issue.record("Expected a pair")
      return
    }
    #expect(split.left.size == input.frames[first]?.size)
    #expect(split.right == CGRect(x: 600, y: 0, width: 400, height: 800))
  }

  @Test func cancellationBeforeSelectionReturnsOnce() throws {
    let (spaces, input) = try desktop()
    var compare = CompareSession()
    #expect(compare.end(.dismiss, in: spaces.model) == nil)
    try compare.start(focused: first, in: spaces, input: input)
    let dismissal = compare.end(.dismiss, in: spaces.model)
    let plan = try #require(dismissal)
    #expect(plan.activate == first && plan.borrowed == nil)
    #expect(compare.end(.interrupted, in: spaces.model) == nil)
    #expect(compare.phase == .returning(plan))
    #expect(throws: CompareRefusal.wrongPhase) {
      try compare.start(focused: first, in: spaces, input: input)
    }
    compare.returned()
    compare.returned()
    #expect(compare.end(.dismiss, in: spaces.model) == nil)
    #expect(compare.phase == .idle)
  }

  @Test func failedStartsAndSelectionsLeaveThePreviousPhaseIntact() throws {
    var (spaces, input) = try desktop()
    var compare = CompareSession()
    #expect(throws: CompareRefusal.unavailable(sibling)) {
      try compare.start(focused: sibling, in: spaces, input: input)
    }
    #expect(throws: CompareRefusal.tooNarrow) {
      try compare.start(
        focused: first, in: spaces, input: input, fixed: [first],
        pickerMinimum: CGSize(width: 401, height: 200))
    }
    input.minimums[first] = CGSize(width: 550, height: 801)
    #expect(throws: CompareRefusal.tooShort) {
      try compare.start(focused: first, in: spaces, input: input)
    }
    #expect(compare.phase == .idle)
    input.minimums[first] = CGSize(width: 550, height: 800)
    try compare.start(focused: first, in: spaces, input: input)
    let picker = compare
    #expect(throws: CompareRefusal.duplicate) {
      try compare.selecting(first, in: spaces, input: input)
    }
    input.minimums[remote] = CGSize(width: 451, height: 200)
    #expect(throws: CompareRefusal.tooNarrow) {
      try compare.selecting(remote, in: spaces, input: input)
    }
    input.minimums[remote] = CGSize(width: 450, height: 801)
    #expect(throws: CompareRefusal.tooShort) {
      try compare.selecting(remote, in: spaces, input: input)
    }
    input.minimums[remote] = nil
    input.frames[sibling] = nil
    #expect(throws: CompareRefusal.unavailable(sibling)) {
      try compare.selecting(sibling, in: spaces, input: input)
    }
    spaces.remove(remote)
    #expect(throws: CompareRefusal.unavailable(remote)) {
      try compare.selecting(remote, in: spaces, input: input)
    }
    spaces.remove(first)
    #expect(throws: CompareRefusal.unavailable(first)) {
      try compare.selecting(hidden, in: spaces, input: input)
    }
    #expect(compare == picker)
    let dismissal = compare.end(.dismiss, in: spaces.model)
    let plan = try #require(dismissal)
    #expect(plan.original == nil && plan.activate == nil)
  }

  @Test(arguments: [true, false])
  func closingEitherWindowRestoresOnlyTheSurvivor(closeFirst: Bool) throws {
    let (initial, input) = try desktop()
    var spaces = initial
    var compare = CompareSession()
    try compare.start(focused: first, in: spaces, input: input)
    compare = try compare.selecting(remote, in: spaces, input: input)
    spaces.remove(closeFirst ? first : remote)
    let interruption = compare.end(.interrupted, in: spaces.model)
    let plan = try #require(interruption)
    #expect(plan.original?.window == (closeFirst ? nil : first))
    #expect(plan.borrowed?.window == (closeFirst ? remote : nil))
    #expect(plan.activate == nil)
  }
}
