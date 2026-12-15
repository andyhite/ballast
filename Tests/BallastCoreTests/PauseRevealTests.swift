import BallastCore
import CoreGraphics
import Testing

private let a = WindowID(pid: 20, number: 1)
private let b = WindowID(pid: 20, number: 2)
private let c = WindowID(pid: 30, number: 3)
private let home = CGRect(x: 100, y: 100, width: 800, height: 600)

private func area(_ x: CGFloat, _ w: CGFloat, _ h: CGFloat) -> ScreenArea {
  let cocoa = CGRect(x: x, y: -h, width: w, height: h)
  return ScreenArea(id: 1, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let laptop = area(0, 1512, 982)
private func saved(_ records: [RecoveryRecord]) -> RecoveryState {
  var state = RecoveryState()
  state.hidden = records
  return state
}

private func key(_ id: WindowID) -> WindowKey {
  WindowKey(pid: id.pid, started: 1000, number: id.number)
}

private final class Client: ConcealClient {
  var frames: [WindowID: CGRect]
  var minimized: Set<WindowID> = []
  var failing: Set<WindowID> = []
  var touched: [WindowID] = []

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    failing.contains(window) ? .failure(.unresponsive) : .success(frames[window]!)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    touched.append(window)
    frames[window] = target
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    failing.contains(window) ? .failure(.unresponsive) : .success(minimized.contains(window))
  }

  func unminimize(_ window: WindowID) -> Result<Void, FrameError> {
    touched.append(window)
    minimized.remove(window)
    return .success(())
  }
}

private func parked(_ ids: [WindowID], client: Client) -> Concealer {
  var concealer = Concealer()
  for id in ids { _ = concealer.conceal(id, screens: [laptop], client: client) }
  return concealer
}

private func pause(
  _ recovery: inout Recovery, _ concealer: inout Concealer, client: Client,
  live: Bool = true, hiddenApps: Set<Int32> = [], screens: [ScreenArea] = [laptop]
) -> [WindowID] {
  recovery.revealForPause(
    live: { _ in live }, concealer: &concealer, appHidden: { hiddenApps.contains($0.pid) },
    screens: screens, client: client)
}

@Suite struct PauseRevealTests {
  @Test func revealsBallastHidesAndReturnsNothing() {
    let client = Client([a: home, b: home])
    var concealer = parked([a, b], client: client)
    var recovery = Recovery()
    #expect(pause(&recovery, &concealer, client: client).isEmpty)
    #expect(client.frames[a] == home && client.frames[b] == home)
    #expect(concealer.concealed.isEmpty)
  }

  @Test func userHiddenAppAndUserMinimizedWindowsAreNotTouched() {
    let client = Client([a: home, b: home, c: home])
    var concealer = parked([a, b, c], client: client)
    client.minimized.insert(c)
    let parkedA = client.frames[a]
    client.touched = []
    var recovery = Recovery()
    let left = pause(&recovery, &concealer, client: client, hiddenApps: [20])
    #expect(left == [a, b, c])
    #expect(client.frames[a] == parkedA)
    #expect(client.touched.isEmpty)
    client.minimized = []
    #expect(pause(&recovery, &concealer, client: client, hiddenApps: [20]) == [a, b])
    #expect(client.touched == [c])
    #expect(concealer.concealed[a] != nil && concealer.concealed[b] != nil)
  }

  @Test func legacyMinimizeComesBackOnlyWhenItsAppIsVisible() {
    let client = Client([a: home])
    client.minimized.insert(a)
    let record = RecoveryRecord(window: key(a), restore: home, minimized: true)
    let state = saved([record])
    var recovery = Recovery(state)
    var concealer = Concealer()
    #expect(pause(&recovery, &concealer, client: client, hiddenApps: [20]) == [a])
    #expect(client.minimized == [a] && client.touched.isEmpty)
    #expect(pause(&recovery, &concealer, client: client).isEmpty)
    #expect(client.minimized.isEmpty)
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func readErrorsFailClosedAndRetrySucceeds() {
    let client = Client([a: home, b: home])
    var concealer = parked([a, b], client: client)
    client.failing = [a]
    client.touched = []
    var recovery = Recovery()
    #expect(pause(&recovery, &concealer, client: client) == [a])
    #expect(client.touched == [b])
    client.failing = []
    #expect(pause(&recovery, &concealer, client: client).isEmpty)
    #expect(client.frames[a] == home)
  }

  @Test func carriedAndUnmatchedRecordsStayUnresolved() {
    let client = Client([a: CGRect(x: 1600, y: 0, width: 800, height: 600)])
    let carried = RecoveryRecord(window: key(a), restore: home, parked: client.frames[a])
    let gone = RecoveryRecord(window: key(c), restore: home)
    var recovery = Recovery(saved([carried, gone]))
    var concealer = Concealer()
    let liveA = recovery.revealForPause(
      live: { $0 == key(a) }, concealer: &concealer, appHidden: { _ in false },
      screens: [laptop], client: client)
    #expect(liveA == [c])
    #expect(client.frames[a] == home)
    #expect(recovery.leftover.hidden == [gone])
  }

  @Test func recordedUnreadableWindowStaysForNextAttempt() {
    let client = Client([a: home])
    client.failing = [a]
    let record = RecoveryRecord(window: key(a), restore: home)
    var recovery = Recovery(saved([record]))
    var concealer = Concealer()
    #expect(pause(&recovery, &concealer, client: client) == [a])
    #expect(recovery.leftover.hidden == [record])
    client.failing = []
    client.frames[a] = CGRect(x: 1600, y: 0, width: 800, height: 600)
    #expect(pause(&recovery, &concealer, client: client).isEmpty)
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func windowComesBackOntoTheCurrentDisplays() {
    let client = Client([a: home])
    var concealer = parked([a], client: client)
    let moved = area(5000, 1000, 800)  // the old display is gone
    var recovery = Recovery()
    #expect(pause(&recovery, &concealer, client: client, screens: [moved]).isEmpty)
    #expect(Concealer.isReachable(client.frames[a]!, on: [moved]))
  }
}
