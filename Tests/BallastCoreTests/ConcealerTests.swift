import BallastCore
import CoreGraphics
import Testing

private let notes1 = WindowID(pid: 20, number: 201)
private let notes2 = WindowID(pid: 20, number: 202)
private let terminal = WindowID(pid: 30, number: 301)
private let clamper = WindowID(pid: 40, number: 401)

/// A screen given directly in Accessibility coordinates (y down from the primary's top).
private func screen(_ id: UInt32, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat)
  -> ScreenArea
{
  let cocoa = CGRect(x: x, y: -y - h, width: w, height: h)
  return ScreenArea(id: id, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let laptop = screen(1, 0, 0, 1512, 982)
/// Side by side: an external right of the laptop, tops aligned.
private let right = screen(2, 1512, 0, 2560, 1440)
/// Stacked: an external below the laptop.
private let below = screen(3, 0, 982, 1920, 1080)
/// Left of the primary: negative coordinates.
private let left = screen(4, -2560, -200, 2560, 1440)

/// A window server stand-in. Clamping apps keep the whole window inside `bounds`; others take
/// any position. Apps can refuse to minimize or stop answering.
private final class FakeClient: ConcealClient {
  var frames: [WindowID: CGRect]
  var minimized: Set<WindowID> = []
  var clamping: Set<Int32> = []
  var bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
  var refuseMinimize: Set<Int32> = []
  var unresponsive: Set<Int32> = []
  var minimizeCalls: [WindowID] = []

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    guard let frame = frames[window] else { return .failure(.rejected) }
    return .success(frame)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    var frame = target
    if clamping.contains(window.pid) {
      frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
      frame.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
    }
    frames[window] = frame
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    return .success(minimized.contains(window))
  }

  func setMinimized(_ flag: Bool, of window: WindowID) -> Result<Void, FrameError> {
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    minimizeCalls.append(window)
    if refuseMinimize.contains(window.pid) { return .success(()) }
    if flag { minimized.insert(window) } else { minimized.remove(window) }
    return .success(())
  }
}

private func ok(_ result: Result<Void, ConcealError>) -> Bool {
  if case .success = result { true } else { false }
}

private func failure(_ result: Result<Void, ConcealError>) -> ConcealError? {
  if case .failure(let error) = result { error } else { nil }
}

private func hidden(_ frame: CGRect, _ screens: [ScreenArea]) -> Bool {
  Concealer.exposure(frame, on: screens) <= Concealer.maxExposure
}

@Suite struct ConcealerTests {
  let window = CGRect(x: 100, y: 100, width: 800, height: 600)

  @Test func laptopParksBottomRightLeavingASliver() {
    let spot = Concealer.parkingSpots(for: window, on: [laptop]).first
    #expect(spot == CGRect(x: 1511, y: 981, width: 800, height: 600))
    #expect(Concealer.exposure(spot!, on: [laptop]) == 1)
  }

  @Test func sideBySideSkipsCornersTheNeighborCovers() {
    let screens = [laptop, right]
    let spots = Concealer.parkingSpots(for: window, on: screens)
    // The laptop's right corners lie on the external; its left corners are free.
    #expect(spots.first == CGRect(x: -799, y: 981, width: 800, height: 600))
    #expect(spots.allSatisfy { hidden($0, screens) })
    #expect(!spots.contains(CGRect(x: 1511, y: 981, width: 800, height: 600)))
  }

  @Test func stackedSkipsCornersTheScreenBelowCovers() {
    let screens = [laptop, below]
    let spots = Concealer.parkingSpots(for: window, on: screens)
    #expect(!spots.contains { $0.minY == 981 && $0.minX < 1512 })
    #expect(spots.allSatisfy { hidden($0, screens) })
    #expect(!spots.isEmpty)
  }

  @Test func diagonalNeighborCoversTheCornerItTouches() {
    let diagonal = screen(5, 1512, 982, 1920, 1080)
    let spots = Concealer.parkingSpots(for: window, on: [laptop, diagonal])
    #expect(!spots.contains(CGRect(x: 1511, y: 981, width: 800, height: 600)))
  }

  @Test func negativeCoordinatesParkOnTheirOwnScreen() {
    let onLeft = CGRect(x: -2000, y: 0, width: 800, height: 600)
    let screens = [laptop, left]
    let spot = Concealer.parkingSpots(for: onLeft, on: screens).first!
    // Home first: the left screen's bottom-right corner reaches below the laptop, not onto it.
    #expect(spot == CGRect(x: -1, y: 1239, width: 800, height: 600))
    #expect(hidden(spot, screens))
  }

  @Test func concealThenRevealRestoresTheExactFrame() {
    let client = FakeClient([notes1: window])
    var concealer = Concealer()
    #expect(concealer.conceal(notes1, screens: [laptop], client: client) == .success(true))
    #expect(hidden(client.frames[notes1]!, [laptop]))
    #expect(client.minimizeCalls.isEmpty)
    #expect(ok(concealer.reveal(notes1, screens: [laptop], client: client)))
    #expect(client.frames[notes1] == window)
    #expect(concealer.concealed.isEmpty)
  }

  @Test func appThatClampsMovesIsMinimizedInsteadAndComesBack() {
    let client = FakeClient([clamper: window])
    client.clamping = [clamper.pid]
    var concealer = Concealer()
    #expect(concealer.conceal(clamper, screens: [laptop], client: client) == .success(true))
    #expect(client.minimized == [clamper])
    // Minimized from its own frame, not from a failed parking spot.
    #expect(client.frames[clamper] == window)
    #expect(concealer.concealed[clamper]?.method == .minimized)
    #expect(ok(concealer.reveal(clamper, screens: [laptop], client: client)))
    #expect(client.minimized.isEmpty)
    #expect(client.frames[clamper] == window)
  }

  @Test func twoWindowsOfOneAppSwitchIndependently() {
    let other = CGRect(x: 300, y: 200, width: 500, height: 400)
    let client = FakeClient([notes1: window, notes2: other])
    var concealer = Concealer()
    // Space 2 (notes2) is hidden; switching to it hides Space 1 (notes1).
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [notes2], screens: [laptop], client: client)
    #expect(report.failure == nil)
    #expect(report.concealed == [notes1] && report.revealed == [notes2])
    #expect(hidden(client.frames[notes1]!, [laptop]))
    #expect(client.frames[notes2] == other)
    // And back again, repeatedly.
    for _ in 0..<3 {
      _ = concealer.switchSpaces(
        conceal: [notes2], reveal: [notes1], screens: [laptop], client: client)
      _ = concealer.switchSpaces(
        conceal: [notes1], reveal: [notes2], screens: [laptop], client: client)
    }
    #expect(client.frames[notes2] == other)
    #expect(concealer.concealed[notes1]?.restore == window)
    #expect(client.minimizeCalls.isEmpty)
  }

  @Test func userMinimizedWindowIsNeitherConcealedNorRestored() {
    let client = FakeClient([notes1: window, terminal: window])
    client.minimized = [notes1]
    var concealer = Concealer()
    let away = concealer.switchSpaces(
      conceal: [notes1, terminal], reveal: [], screens: [laptop], client: client)
    #expect(away.concealed == [terminal])
    let back = concealer.switchSpaces(
      conceal: [], reveal: [notes1, terminal], screens: [laptop], client: client)
    #expect(back.revealed == [terminal])
    #expect(client.minimized == [notes1])
    #expect(client.minimizeCalls.isEmpty)
  }

  @Test func concealFailureRollsBackAndNamesTheWindow() {
    let client = FakeClient([terminal: window, clamper: window, notes2: window])
    client.clamping = [clamper.pid]
    client.refuseMinimize = [clamper.pid]
    var concealer = Concealer()
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    let report = concealer.switchSpaces(
      conceal: [terminal, clamper], reveal: [notes2], screens: [laptop], client: client)
    #expect(report.failure?.window == clamper)
    #expect(report.failure?.step == .conceal)
    #expect(report.failure?.error == .noSafeSpot)
    #expect(report.failure?.stranded == [])
    #expect(report.concealed.isEmpty && report.revealed.isEmpty)
    // Prior state: the outgoing Space is back where it was, the incoming one still hidden.
    #expect(client.frames[terminal] == window)
    #expect(client.frames[clamper] == window)
    #expect(hidden(client.frames[notes2]!, [laptop]))
    #expect(Set(concealer.concealed.keys) == [notes2])
  }

  @Test func revealFailureRollsBackTheWholeSwitch() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var concealer = Concealer()
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    _ = concealer.conceal(terminal, screens: [laptop], client: client)
    client.unresponsive = [terminal.pid]
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [notes2, terminal], screens: [laptop], client: client)
    #expect(report.failure?.window == terminal)
    #expect(report.failure?.error == .frame(.unresponsive))
    #expect(report.failure?.stranded == [])
    #expect(client.frames[notes1] == window)
    #expect(hidden(client.frames[notes2]!, [laptop]))
    #expect(Set(concealer.concealed.keys) == [notes2, terminal])
  }

  @Test func revealAfterItsDisplayIsGoneLandsOnARemainingScreen() {
    let onRight = CGRect(x: 2000, y: 100, width: 800, height: 600)
    let client = FakeClient([notes1: onRight])
    var concealer = Concealer()
    _ = concealer.conceal(notes1, screens: [laptop, right], client: client)
    #expect(ok(concealer.reveal(notes1, screens: [laptop], client: client)))
    #expect(Concealer.isReachable(client.frames[notes1]!, on: [laptop]))
  }

  @Test func unrevealableWindowKeepsItsRecord() {
    let client = FakeClient([notes1: window])
    var concealer = Concealer()
    _ = concealer.conceal(notes1, screens: [laptop], client: client)
    client.unresponsive = [notes1.pid]
    #expect(
      failure(concealer.reveal(notes1, screens: [laptop], client: client)) == .frame(.unresponsive))
    #expect(concealer.concealed[notes1] != nil)
  }
}
