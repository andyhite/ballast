import AppKit
import BallastCore
import Synchronization
import Testing

@testable import Ballast

extension WindowPreviews {
  convenience init(
    enabled: @escaping () -> Bool, currentName: @escaping (WindowID) -> WindowName?,
    preflight: @escaping () -> Bool, capture: @escaping Capture
  ) {
    self.init(
      enabled: enabled, currentName: currentName, preflight: preflight, canShare: { _ in true },
      discover: { capture })
  }
}

@MainActor
private final class Picker {
  var enabled = true
  var permission = true
  var checks = 0
  var tracker = TrackedApps()
  let ids = (1...4).map { WindowID(pid: 987_654, number: $0) }
  let space = SpaceModel(names: ["Work"]).spaceOrder[0]
  var requests: [WindowID] = []
  var reply: @MainActor (WindowID) async -> CGImage? = { _ in nil }
  lazy var source = makeSource()

  private func makeSource() -> WindowPreviews {
    WindowPreviews(
      enabled: { [unowned self] in enabled },
      currentName: { [unowned self] in tracker.name(of: $0) },
      preflight: { [unowned self] in
        checks += 1
        return permission
      },
      capture: { [unowned self] id in
        requests.append(id)
        return await reply(id)
      })
  }

  init() {
    tracker.reconcile(pid: ids[0].pid, listed: ids, alive: nil)
  }

  func window(_ index: Int) -> WindowSummary {
    let id = ids[index]
    return WindowSummary(
      id: id, app: "Editor", title: "Document", name: tracker.name(of: id), space: space,
      listed: false, concealed: true, overflowed: true)
  }
}

/// Hold each ScreenCaptureKit callback until the test explicitly answers it.
final class SlideCaptureProbe: Sendable {
  typealias Discovery = @Sendable (WindowSnapshots.Capture?) -> Void
  let queue = DispatchQueue(label: "capture-probe")
  let available = DispatchSemaphore(value: 1)
  let checks = Mutex(0)
  let permission = Mutex(true)
  let shareable = Mutex(true)
  private let pending = Mutex<Discovery?>(nil)

  var source: WindowSnapshots.Source {
    WindowSnapshots.Source(
      queue: queue, available: available,
      preflight: {
        self.checks.withLock { $0 += 1 }
        return self.permission.withLock { $0 }
      },
      shareable: { _ in self.shareable.withLock { $0 } },
      discover: { reply in self.pending.withLock { $0 = reply } })
  }

  func discovery() -> Discovery? {
    queue.sync {}
    return pending.withLock { reply in
      defer { reply = nil }
      return reply
    }
  }

  func expectReleasedOnce() {
    queue.sync {}
    let acquired = available.wait(timeout: .now())
    #expect(acquired == .success)
    #expect(available.wait(timeout: .now()) == .timedOut)
    if acquired == .success { available.signal() }
  }

  func settle() async {
    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
  }
}

@Suite @MainActor struct WindowPreviewsTests {
  private func image(width: Int = 32, solid: Bool = false, transparent: Bool = false) throws
    -> CGImage
  {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    if !transparent {
      context.setFillColor(gray: 0, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: width, height: 32))
      if !solid {
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 32))
      }
    }
    return try #require(context.makeImage())
  }

  @Test func optOutSkipsEvenPreflightAndDenialNeverCaptures() throws {
    let picker = Picker()
    let name = try #require(picker.window(0).name)
    picker.tracker.rename(name, to: "Draft")
    picker.enabled = false
    let off = picker.source.preview(for: picker.window(0))
    #expect(off.icon != nil && off.thumbnail == nil && off.task == nil)
    #expect(picker.checks == 0)
    picker.enabled = true
    picker.permission = false
    let denied = picker.source.preview(for: picker.window(0))
    #expect(denied.icon != nil && denied.thumbnail == nil && denied.task == nil)
    #expect(picker.checks == 1 && picker.requests.isEmpty)
  }

  @Test func onlyRequestedWindowsCaptureAndFailuresStayLocal() async throws {
    let picker = Picker()
    let good = try image()
    let first = picker.ids[0]
    picker.reply = { $0 == first ? nil : good }
    let failed = picker.source.preview(for: picker.window(0))
    let other = picker.source.preview(for: picker.window(1))
    #expect(failed.icon != nil && other.icon != nil && other.thumbnail == nil)
    #expect(picker.source.preview(for: picker.window(1)) === other)
    let jobs = [failed.task, other.task]
    for job in jobs { await job?.value }
    #expect(failed.thumbnail == nil && failed.icon != nil)
    #expect(other.thumbnail === good)
    #expect(picker.requests.count == 2 && Set(picker.requests) == Set(picker.ids.prefix(2)))
    picker.source.dismiss()
    #expect(other.thumbnail == nil)
  }

  @Test func retitleKeepsTheRowAndItsThumbnail() async throws {
    let picker = Picker()
    let good = try image()
    picker.reply = { _ in good }
    let row = picker.source.preview(for: picker.window(0))
    await row.task?.value
    let id = picker.ids[0]
    let retitled = WindowSummary(
      id: id, app: "Editor", title: "Renamed", name: picker.tracker.name(of: id),
      space: picker.space, listed: false, concealed: true, overflowed: true)
    #expect(picker.source.preview(for: retitled) === row)
    #expect(row.thumbnail === good && picker.requests.count == 1)
  }

  @Test func discoveryIsSharedAcrossRowsAndResetOnDismiss() async throws {
    let picker = Picker()
    let good = try image()
    var loads = 0
    var checked: [WindowID] = []
    let source = WindowPreviews(
      enabled: { true }, currentName: picker.tracker.name, preflight: { true },
      canShare: {
        checked.append($0)
        return true
      },
      discover: {
        loads += 1
        await Task.yield()
        return { _ in good }
      })
    for presentation in 1...2 {
      let rows = picker.ids.indices.map { source.preview(for: picker.window($0)) }
      for task in rows.prefix(2).compactMap(\.task) { await task.value }
      for row in rows.suffix(2) { await row.task?.value }
      #expect(rows.allSatisfy { $0.thumbnail === good })
      #expect(loads == presentation)
      #expect(Set(checked) == Set(picker.ids))
      checked.removeAll()
      source.dismiss()
    }
  }

  @Test func emptyAndOversizedCapturesKeepTheIcon() async throws {
    let picker = Picker()
    for result in [try image(solid: true), try image(transparent: true), try image(width: 385)] {
      picker.reply = { _ in result }
      let row = picker.source.preview(for: picker.window(0))
      let job = try #require(row.task)
      await job.value
      #expect(row.icon != nil && row.thumbnail == nil)
      picker.source.discard(row)
    }
    #expect(picker.requests.count == 3)
  }

  @Test(arguments: [true, false])
  func permissionOrSettingLossClearsReadyAndLateImages(permission: Bool) async throws {
    let picker = Picker()
    let good = try image()
    picker.reply = { _ in good }
    let ready = picker.source.preview(for: picker.window(0))
    await ready.task?.value
    #expect(ready.thumbnail === good)
    picker.reply = { [unowned picker] _ in
      if permission { picker.permission = false } else { picker.enabled = false }
      return good
    }
    let late = picker.source.preview(for: picker.window(1))
    await late.task?.value
    #expect(ready.thumbnail == nil && late.thumbnail == nil)
    #expect(late.icon != nil && ready.icon != nil)
  }

  @Test func tabSwitchCapturesPhysicalTargetAndDropsStaleImage() async throws {
    let good = try image()
    let logical = WindowID(pid: 987_654, number: 1)
    let tabA = WindowID(pid: logical.pid, number: 2)
    let tabB = WindowID(pid: logical.pid, number: 3)
    var tabs = NativeTabRouting<String>(pid: logical.pid)
    _ = tabs.reconcile(listed: [logical], alive: nil) { _ in "shared" }
    _ = tabs.reconcile(listed: [tabA], alive: nil) { _ in "shared" }
    let space = SpaceModel(names: ["Work"]).spaceOrder[0]
    func summary() -> WindowSummary {
      WindowSummary(
        id: logical, app: "Editor", title: "Document", name: tabs.name(of: logical), space: space,
        listed: false, concealed: true, overflowed: true)
    }
    var requests: [WindowID] = []
    let source = WindowPreviews(
      enabled: { true }, currentName: { tabs.name(of: $0) }, preflight: { true },
      capture: { id in
        requests.append(id)
        if id == tabA { _ = tabs.reconcile(listed: [tabB], alive: nil) { _ in "shared" } }
        return good
      })
    let stale = source.preview(for: summary())
    await stale.task?.value
    #expect(requests == [tabA] && stale.thumbnail == nil)
    let fresh = source.preview(for: summary())
    await fresh.task?.value
    #expect(requests == [tabA, tabB] && fresh.thumbnail === good)
    _ = tabs.reconcile(listed: [], alive: nil) { _ in "shared" }
    let gap = source.preview(for: summary())
    #expect(gap.task == nil && gap.icon != nil && requests.count == 2)
  }

  @Test func refreshRevokesAlreadyDisplayedPixelsWithoutAnotherRequest() async throws {
    let picker = Picker()
    weak var released: CGImage?
    picker.reply = { _ in
      let result = try? image()
      released = result
      return result
    }
    let row = picker.source.preview(for: picker.window(0))
    await row.task?.value
    #expect(row.thumbnail != nil)
    picker.permission = false
    picker.source.refresh()
    #expect(row.thumbnail == nil && released == nil)
  }

  @Test(arguments: [true, false])
  func closedOrRecycledWindowsRejectLateReplies(replace: Bool) async throws {
    let picker = Picker()
    let good = try image()
    let old = picker.window(0)
    picker.reply = { [unowned picker] id in
      if replace {
        picker.tracker.reconcile(pid: id.pid, listed: picker.ids, alive: nil, replaced: [id])
      } else {
        picker.tracker.terminate(id.pid)
      }
      return good
    }
    let row = picker.source.preview(for: old)
    await row.task?.value
    #expect(row.thumbnail == nil && row.icon != nil)
    #expect(picker.source.preview(for: old).task == nil)
    if replace {
      picker.reply = { _ in good }
      let fresh = picker.source.preview(for: picker.window(0))
      picker.source.discard(row)
      await fresh.task?.value
      #expect(fresh.thumbnail === good && row.thumbnail == nil)
    }
  }

  @Test func rapidDismissAndReopenKeepsCancelledWorkWithinTheLimit() async throws {
    let picker = Picker()
    let stale = try image()
    let good = try image(width: 48)
    let (starts, notify) = AsyncStream<Void>.makeStream()
    var replies: [CheckedContinuation<CGImage?, Never>] = []
    picker.reply = { _ in
      await withCheckedContinuation { continuation in
        replies.append(continuation)
        notify.yield(())
      }
    }
    let old = picker.ids.indices.map { picker.source.preview(for: picker.window($0)) }
    let jobs = old.compactMap(\.task)
    try #require(jobs.count == 2)
    for await _ in starts.prefix(2) {}
    picker.source.dismiss()
    #expect(jobs.allSatisfy { $0.isCancelled })
    let reopened = picker.source.preview(for: picker.window(0))
    #expect(reopened !== old[0] && reopened.task == nil)
    picker.reply = { _ in good }
    for reply in replies { reply.resume(returning: stale) }
    for job in jobs { await job.value }
    await reopened.task?.value
    #expect(old.allSatisfy { $0.thumbnail == nil })
    #expect(reopened.thumbnail === good)
    #expect(picker.requests.count == 3 && picker.requests.last == picker.ids[0])
  }

  @Test func sharingRequiresMatchingOwnerNumberAndExplicitAccess() {
    let id = WindowID(pid: 23, number: 50)
    var entry: [String: Any] = [
      kCGWindowOwnerPID as String: NSNumber(value: id.pid),
      kCGWindowNumber as String: NSNumber(value: id.number),
    ]
    #expect(!WindowSnapshots.shareable(id, entry: entry))
    entry[kCGWindowSharingState as String] = CGWindowSharingType.none.rawValue
    #expect(!WindowSnapshots.shareable(id, entry: entry))
    entry[kCGWindowSharingState as String] = CGWindowSharingType.readOnly.rawValue
    #expect(WindowSnapshots.shareable(id, entry: entry))
    #expect(!WindowSnapshots.shareable(WindowID(pid: 24, number: 50), entry: entry))
    #expect(!WindowSnapshots.shareable(WindowID(pid: 23, number: 51), entry: entry))
  }

  @Test nonisolated func stalledDiscoveryReleasesOnlyOnceEvenWhenItRepliesLate() throws {
    let queue = DispatchQueue(label: "snapshot-test")
    let available = DispatchSemaphore(value: 0)
    let discovery = DispatchGroup()
    discovery.enter()
    WindowSnapshots.releaseWhenFinished(
      discovery, available: available, deadline: .now(), queue: queue)
    // Take the permit for the next batch while discovery still hasn't replied.
    try #require(available.wait(timeout: .now() + 1) == .success)
    discovery.leave()
    queue.sync {}
    #expect(available.wait(timeout: .now()) == .timedOut)
  }

  private func frames(_ numbers: Int...) -> [WindowFrame] {
    numbers.map {
      WindowFrame(WindowID(pid: 7, number: $0), CGRect(x: 0, y: 0, width: 100, height: 100))
    }
  }

  @Test func unroutableWindowsNeverBuildSnapshots() {
    #expect(WindowSnapshots([], target: { $0 }) == nil)
    #expect(WindowSnapshots(frames(1), target: { _ in nil }) == nil)
  }

  @Test(arguments: [true, false])
  func deniedOrProtectedNeverDiscovers(denied: Bool) throws {
    let probe = SlideCaptureProbe()
    probe.permission.withLock { $0 = !denied }
    probe.shareable.withLock { $0 = denied }
    let snapshots = try #require(WindowSnapshots(frames(1), target: { $0 }))
    snapshots.start(using: probe.source)
    #expect(probe.discovery() == nil)
    probe.expectReleasedOnce()
  }

  @Test(arguments: [1, 2, 3])
  func cancellationDuringSharingLookupStopsNewRequests(cancelAt: Int) throws {
    let probe = SlideCaptureProbe()
    let batch = try #require(WindowSnapshots(frames(1, 2), target: { $0 }))
    let lookups = Mutex(0)
    // Check both windows before discovery, then check the shareable one before capture.
    batch.start(
      using: WindowSnapshots.Source(
        queue: probe.queue, available: probe.available, preflight: { true },
        shareable: { owner in
          let index = lookups.withLock {
            $0 += 1
            return $0
          }
          if index == cancelAt { batch.cancel() }
          return owner.number == 1
        }, discover: probe.source.discover))
    let found = probe.discovery()
    #expect((found != nil) == (cancelAt == 3))
    found? { _, _, done in
      Issue.record("Requested a screenshot after cancellation")
      done(nil)
    }
    #expect(lookups.withLock { $0 } == cancelAt)
    probe.expectReleasedOnce()
  }

  @Test func heldScreenshotKeepsPermitAndDeliversToLogicalWindow() async throws {
    let good = try image()
    let probe = SlideCaptureProbe()
    let logical = WindowID(pid: 7, number: 1)
    let physical = WindowID(pid: 7, number: 9)
    let batch = try #require(WindowSnapshots(frames(1), target: { _ in physical }))
    var delivered: CGImage?
    batch.whenReady(logical) { delivered = $0 }
    batch.start(using: probe.source)
    let found = try #require(probe.discovery())
    var reply: (@Sendable (CGImage?) -> Void)?
    found { id, _, done in
      #expect(id == physical)
      reply = done
    }
    let next = try #require(WindowSnapshots(frames(2), target: { $0 }))
    next.start(using: probe.source)
    #expect(probe.discovery() == nil)
    let finish = try #require(reply)
    finish(good)
    await probe.settle()
    #expect(delivered === good)
    probe.expectReleasedOnce()
  }

  @Test(arguments: [true, false], [true, false])
  func lossBeforeOrAfterScreenshotDropsTheImage(permission: Bool, before: Bool) async throws {
    let good = try image()
    let probe = SlideCaptureProbe()
    func loseAccess() {
      if permission {
        probe.permission.withLock { $0 = false }
      } else {
        probe.shareable.withLock { $0 = false }
      }
    }
    let snapshots = try #require(WindowSnapshots(frames(1), target: { $0 }))
    var updates = 0
    snapshots.whenReady(WindowID(pid: 7, number: 1)) { _ in updates += 1 }
    snapshots.start(using: probe.source)
    let found = try #require(probe.discovery())
    if before { loseAccess() }
    var requested = false
    found { _, _, reply in
      requested = true
      loseAccess()
      reply(good)
    }
    await probe.settle()
    #expect(requested == !before && updates == 0)
  }

  @Test func staleOwnerIsRevalidatedAwayBeforeCapture() throws {
    let probe = SlideCaptureProbe()
    let snapshots = try #require(WindowSnapshots(frames(1), target: { $0 }))
    snapshots.start(using: probe.source)
    let found = try #require(probe.discovery())
    snapshots.revalidate(7, target: { _ in nil })
    found { _, _, done in
      Issue.record("Requested a stale physical owner")
      done(nil)
    }
    probe.expectReleasedOnce()
  }

  @Test nonisolated func completedDiscoveryReleasesBeforeWatchdog() throws {
    let queue = DispatchQueue(label: "snapshot-test")
    let available = DispatchSemaphore(value: 0)
    let discovery = DispatchGroup()
    discovery.enter()
    WindowSnapshots.releaseWhenFinished(
      discovery, available: available, deadline: .now() + 0.1, queue: queue)
    discovery.leave()
    queue.sync {}
    try #require(available.wait(timeout: .now()) == .success)
    #expect(available.wait(timeout: .now() + 0.2) == .timedOut)
  }

  @Test func slideSelectionSkipsRejectedMiddleKeepsNeighboursAndLimits() {
    func frame(_ n: Int, _ side: CGFloat = 100) -> WindowFrame {
      WindowFrame(
        WindowID(pid: 1, number: n), CGRect(x: 0, y: 0, width: side, height: side))
    }
    let three = (1...3).map { frame($0) }
    let picked = WindowSnapshots.slides(
      three, target: { WindowID(pid: 2, number: $0.number) }, shareable: { $0.number != 2 })
    #expect(picked.map(\.logical.number) == [1, 3] && picked.map(\.physical.pid) == [2, 2])
    let many = (1...10).map { frame($0) }
    #expect(
      WindowSnapshots.slides(many, target: { $0 }, shareable: { _ in true }).count == 8)
    // 2048² * 4 = 16MB: four fit in 64MB, the fifth is skipped.
    let big = (1...6).map { frame($0, 4096) }
    #expect(WindowSnapshots.slides(big, target: { $0 }, shareable: { _ in true }).count == 4)
  }

  @Test func captureSizePreservesAspectAndRejectsInvalidGeometry() {
    func size(_ width: CGFloat, _ height: CGFloat) -> CGSize {
      WindowSnapshots.pixelSize(
        CGSize(width: width, height: height), limit: WindowSnapshots.thumbnailSide)
    }
    #expect(size(4096, 2048) == CGSize(width: 384, height: 192))
    #expect(size(600, 1200) == CGSize(width: 192, height: 384))
    #expect(size(30, 90) == CGSize(width: 30, height: 90))
    for invalid in [0, -1, CGFloat.infinity, .nan] {
      #expect(size(invalid, 80) == .zero && size(80, invalid) == .zero)
    }
  }
}
