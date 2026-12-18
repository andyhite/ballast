import BallastCore
import CoreGraphics
import Dispatch
import Testing

@testable import Ballast

@MainActor
struct SpaceBarTargetsTests {
  private let targets = SpaceBarTargets()
  private let bar = BarPresentation(config: .defaults)
  private let ids = SpaceModel(names: (1...8).map(String.init)).spaceOrder
  private let button = CGRect(x: 10, y: 3, width: 78, height: 32)

  private func drain() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }

  @Test func twoDisplaysPublishTheLastFrameOfEveryButtonOnce() async throws {
    let left = BarPresentation(config: .defaults)
    left.phase = .shown
    bar.phase = .shown
    targets.setOrigin(CGPoint(x: -1000, y: -120), for: left)
    targets.setOrigin(CGPoint(x: 0, y: 30), for: bar)
    for (i, space) in ids.enumerated() {
      let panel = i < 4 ? left : bar
      let rect = button.offsetBy(dx: CGFloat(i * 80), dy: 0)
      targets.place(space, in: panel, at: rect)
      targets.place(space, in: panel, at: rect)
    }
    targets.place(ids[0], in: left, at: button.offsetBy(dx: 1, dy: 0))
    await drain()
    let result = try #require(targets.preview(moved: false))
    let frames = Dictionary(uniqueKeysWithValues: result)
    #expect(frames.count == 8)
    #expect(frames[ids[0]] == button.offsetBy(dx: -999, dy: -120))
    #expect(frames[ids[7]] == button.offsetBy(dx: 560, dy: 30))
    #expect(targets.preview(moved: false) == nil)
    targets.place(ids[7], in: bar, at: button.offsetBy(dx: 560, dy: 0))
    #expect(targets.preview(moved: false) == nil)
  }

  @Test func autoHideAndRemovalInvalidateAStationaryPreview() async {
    bar.phase = .shown
    targets.setOrigin(.zero, for: bar)
    targets.place(ids[1], in: bar, at: button)
    #expect(targets.preview(moved: true)?.first?.0 == ids[1])
    bar.phase = .dismissing
    targets.setOrigin(.zero, for: bar)
    #expect(targets.preview(moved: false)?.isEmpty == true)
    bar.phase = .hidden
    targets.place(ids[1], in: bar, at: button.offsetBy(dx: 0, dy: 24))
    #expect(targets.targets.isEmpty)
    bar.phase = .shown
    targets.setOrigin(.zero, for: bar)
    #expect(targets.preview(moved: false)?.first?.1 == button.offsetBy(dx: 0, dy: 24))
    targets.remove(bar)
    #expect(targets.preview(moved: false)?.isEmpty == true)
    let replacement = BarPresentation(config: .defaults)
    replacement.phase = .shown
    targets.setOrigin(.zero, for: replacement)
    targets.place(ids[1], in: replacement, at: button)
    targets.place(ids[1], in: bar, at: nil)
    targets.place(ids[2], in: bar, at: button)
    await drain()
    #expect(targets.targets.map(\.0) == [ids[1]])
    #expect(targets.buttons(in: bar).isEmpty)
  }

  @Test func dragStartAndReleaseReadPendingChangesBeforeMainDrains() async throws {
    bar.phase = .shown
    targets.setOrigin(.zero, for: bar)
    targets.place(ids[1], in: bar, at: button)
    await drain()
    targets.place(ids[1], in: bar, at: nil)
    targets.place(ids[2], in: bar, at: button)
    #expect(targets.buttons(in: bar) == [ids[2]: button])
    let drag = WindowDrag(
      window: WindowID(pid: 1, number: 1),
      start: CGRect(x: 120, y: 150, width: 300, height: 300),
      end: CGRect(x: 20, y: 10, width: 300, height: 300),
      pointer: CGPoint(x: button.midX, y: button.midY))
    let preview = try #require(targets.preview(moved: true))
    #expect(
      drag.dropTarget(
        space: ids[0], frames: [], floats: [], floating: false, displays: [], spaceBar: preview)
        == .spaceBar(ids[2], button))
    targets.place(ids[2], in: bar, at: nil)
    targets.place(ids[3], in: bar, at: button)
    #expect(
      drag.resolve(
        space: ids[0], frames: [], floats: [], floating: false, displays: [],
        spaceBar: targets.targets) == .run([.send(to: ids[3], follow: false)]))
    targets.remove(bar)
    await drain()
    #expect(targets.targets.isEmpty)
  }
}
