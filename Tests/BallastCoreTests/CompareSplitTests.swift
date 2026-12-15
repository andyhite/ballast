import BallastCore
import CoreGraphics
import Testing

private let a = WindowID(pid: 1, number: 1)
private let b = WindowID(pid: 1, number: 2)

private func input(
  bounds: CGRect = CGRect(x: 0, y: 0, width: 1000, height: 600), reserved: EdgeInsets = .init(),
  gap: CGFloat = 0, minimums: [WindowID: CGSize] = [:], frames: [WindowID: CGRect] = [:]
) -> LayoutInput {
  LayoutInput(
    bounds: bounds, reserved: reserved, gap: gap, windows: [a, b], minimums: minimums,
    frames: frames)
}

@Suite struct CompareSplitTests {
  @Test func splitsEvenlyInReservedAreaWithGapAndNegativeOrigin() throws {
    var i = input(
      bounds: CGRect(x: -1000, y: -100, width: 1000, height: 600),
      reserved: EdgeInsets(top: 20, left: 10, bottom: 30, right: 10), gap: 10)
    i.outerGap = 15
    let s = try CompareSplit(input: i, left: a, right: b)
    #expect(s.left == CGRect(x: -975, y: -65, width: 470, height: 520))
    #expect(s.right == CGRect(x: -495, y: -65, width: 470, height: 520))
    #expect(s.dividerX == -500)
  }

  @Test func clampsDragsToMinimums() throws {
    let i = input(minimums: [a: CGSize(width: 300, height: 50)])
    var s = try CompareSplit(input: i, left: a)  // picker needs 40
    s.resize(by: -1000)
    #expect(s.left.width == 300)
    s.resize(by: 5000)
    #expect(s.left.width == 960 && s.right.width == 40 && s.right.maxX == 1000)
  }

  @Test func exactFitAcceptsAndOneLessRefuses() throws {
    let fit = input(
      minimums: [a: CGSize(width: 480, height: 40), b: CGSize(width: 520, height: 600)])
    var s = try CompareSplit(input: fit, left: a, right: b)
    s.resize(by: 100)
    #expect(s.left.width == 480 && s.right.width == 520)
    let over = input(
      minimums: [a: CGSize(width: 481, height: 40), b: CGSize(width: 520, height: 40)])
    #expect(throws: CompareRefusal.tooNarrow) { try CompareSplit(input: over, left: a, right: b) }
    let tall = input(minimums: [a: CGSize(width: 40, height: 601)])
    #expect(throws: CompareRefusal.tooShort) { try CompareSplit(input: tall, left: a, right: b) }
  }

  @Test func oneFixedWindowPinsDividerAndOtherFills() throws {
    let i = input(frames: [b: CGRect(x: 5, y: 5, width: 300, height: 200)])
    var s = try CompareSplit(input: i, left: a, right: b, fixed: [b])
    #expect(s.right.size == CGSize(width: 300, height: 200))
    #expect(s.right.maxX == 1000 && s.left.maxX == 700 && s.left.width == 700)
    #expect(s.right.minY == 200)  // centered vertically
    let before = s
    s.resize(by: 80)
    #expect(s == before)
  }

  @Test func fixedOnLeftPinsLeft() throws {
    let i = input(frames: [a: CGRect(x: 0, y: 0, width: 250, height: 600)])
    let s = try CompareSplit(input: i, left: a, right: b, fixed: [a])
    #expect(s.left == CGRect(x: 0, y: 0, width: 250, height: 600))
    #expect(s.right == CGRect(x: 250, y: 0, width: 750, height: 600))
  }

  @Test func bothFixedCenterInHalvesAndDragClamps() throws {
    let i = input(
      frames: [
        a: CGRect(x: 0, y: 0, width: 300, height: 100),
        b: CGRect(x: 0, y: 0, width: 400, height: 600),
      ])
    var s = try CompareSplit(input: i, left: a, right: b, fixed: [a, b])
    #expect(s.left == CGRect(x: 100, y: 250, width: 300, height: 100))
    #expect(s.right == CGRect(x: 550, y: 0, width: 400, height: 600))
    s.resize(by: 1000)  // left pane may grow to 600; right keeps its 400
    #expect(s.dividerX == 600)
    #expect(s.right == CGRect(x: 600, y: 0, width: 400, height: 600))
    s.resize(by: -1000)
    #expect(s.left.minX == 0 && s.left.width == 300)
    #expect(s.left.maxX <= s.right.minX)
  }

  @Test func refusesImpossibleOrInvalidConstraints() {
    let big = [
      a: CGRect(x: 0, y: 0, width: 700, height: 100),
      b: CGRect(x: 0, y: 0, width: 400, height: 100),
    ]
    #expect(throws: CompareRefusal.tooNarrow) {
      try CompareSplit(input: input(frames: big), left: a, right: b, fixed: [a, b])
    }
    // Fixed window smaller than its declared minimum.
    let small = input(
      minimums: [a: CGSize(width: 200, height: 40)],
      frames: [a: CGRect(x: 0, y: 0, width: 100, height: 100)])
    #expect(throws: CompareRefusal.invalidSize) {
      try CompareSplit(input: small, left: a, fixed: [a])
    }
    #expect(throws: CompareRefusal.invalidSize) {
      try CompareSplit(input: input(), left: a, fixed: [a])
    }
    #expect(throws: CompareRefusal.duplicate) {
      try CompareSplit(input: input(), left: a, right: a)
    }
    #expect(throws: CompareRefusal.invalidSize) {
      try CompareSplit(input: input(), left: a, pickerMinimum: CGSize(width: 0, height: 40))
    }
  }

  @Test func tinyFixedWindowKeepsItsSize() throws {
    let i = input(frames: [a: CGRect(x: 0, y: 0, width: 10, height: 10)])
    let s = try CompareSplit(input: i, left: a, fixed: [a])
    #expect(s.left.size == CGSize(width: 10, height: 10))
  }
}
