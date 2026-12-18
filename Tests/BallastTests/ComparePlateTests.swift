import AppKit
import BallastCore
import Testing

@testable import Ballast

@MainActor
private func render(_ layer: CALayer) -> [UInt8] {
  let w = Int(layer.bounds.width)
  let h = Int(layer.bounds.height)
  var px = [UInt8](repeating: 0, count: w * h * 4)
  px.withUnsafeMutableBytes {
    let ctx = CGContext(
      data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    layer.render(in: ctx)
  }
  return px
}

private func alpha(_ px: [UInt8], _ x: Int, _ y: Int, width: Int) -> UInt8 {
  px[(y * width + x) * 4 + 3]
}

@MainActor
@Suite struct ComparePlateTests {
  let id = WindowID(pid: 987_654, number: 1)

  private func frame() throws -> (WindowFrame, ScreenArea) {
    let ns = try #require(NSScreen.screens.first)
    let area = ScreenArea(
      id: 1, frame: ns.frame, visible: ns.visibleFrame, primaryHeight: ns.frame.height)
    let rect = CGRect(
      x: area.visible.minX + 100, y: area.visible.minY + 120, width: 240, height: 160)
    return (WindowFrame(id, rect), area)
  }

  /// The slide's own plate for the same frame, produced by `show()` rendering offscreen.
  private func transitionPlate(_ o: SlideOverlay, _ f: WindowFrame, _ area: ScreenArea) throws
    -> CALayer
  {
    let slide = try #require(
      WindowSlide(from: 0, to: 1, order: [0, 1], screen: area))
    let proxies = slide.proxies(from: [f], to: [])
    o.show(
      area, reservedTop: 0, proxies: proxies, images: nil, destination: nil, reduceMotion: false)
    return try #require(o.plates.first)
  }

  enum Reply: CaseIterable {
    case live, interrupted, cancelled, disabled, retargeted, wrongOwner
  }

  @Test(arguments: Reply.allCases)
  func onlyLiveOwnerUpgradesTheMovingIcon(_ scenario: Reply) throws {
    let (f, area) = try frame()
    let slide = try #require(WindowSlide(from: 0, to: 1, order: [0, 1], screen: area))
    let physical = WindowID(pid: id.pid, number: 2)
    let image = try #require(
      NSImage(systemSymbolName: "star", accessibilityDescription: nil)?
        .cgImage(forProposedRect: nil, context: nil, hints: nil))
    let o = SlideOverlay(ordersPanels: false)
    defer { o.cancel() }
    o.setCaptureEnabled(true)
    let batch = try #require(WindowSnapshots([f], target: { _ in physical }))
    o.show(
      area, reservedTop: 0, proxies: slide.proxies(from: [f], to: []), images: batch,
      destination: nil, reduceMotion: false)
    let layer = try #require(o.plates.first)
    let began = try #require(layer.animation(forKey: "slide")?.beginTime)
    #expect(layer.contents == nil && layer.sublayers?.first?.contents != nil)
    // Hold the batch and layer even after cancellation to exercise stale main-queue replies.
    switch scenario {
    case .live, .wrongOwner: break
    case .interrupted: _ = try transitionPlate(o, f, area)
    case .cancelled: o.requestCancel()
    case .disabled:
      o.setCaptureEnabled(false)
      o.setCaptureEnabled(true)
    case .retargeted: o.revalidateSnapshots(id.pid) { $0 }
    }
    batch.receive(image, for: id, from: scenario == .wrongOwner ? id : physical)
    if scenario == .live {
      #expect(layer.contents as AnyObject? === image && layer.sublayers?.isEmpty != false)
      #expect(layer.animation(forKey: "slide")?.beginTime == began)
    } else {
      #expect(layer.contents == nil && o.plates.first?.contents == nil)
      #expect(layer.sublayers?.first?.contents != nil)
      if scenario == .interrupted { #expect(o.plates.first !== layer) }
    }
  }

  @Test(arguments: [true, false], [true, false])
  func iconMaskPrecedesUnansweredDiscovery(configured: Bool, enabled: Bool) async throws {
    let (f, area) = try frame()
    let slide = try #require(WindowSlide(from: 0, to: 1, order: [0, 1], screen: area))
    let o = SlideOverlay(ordersPanels: false)
    defer { o.cancel() }
    o.setCaptureEnabled(enabled)
    let destination = SpaceModel(names: ["Work"]).spaceOrder[0]
    let probe = SlideCaptureProbe()
    var installed = false
    o.onSpaceSlide = { [weak o] _ in
      #expect(probe.checks.withLock { $0 } == 0)
      installed = o?.plates.first?.sublayers?.first?.contents != nil
    }
    let maskedBeforeMove = await Task.detached {
      o.install(
        slide, from: [f], to: [], reservedTop: 0, destination: destination, snapshots: configured,
        target: { $0 }, source: probe.source, reduceMotion: false)
      // The worker can now make the first AX write, with discovery still unanswered.
      return o.presented()[f.window] != nil
    }.value
    #expect(maskedBeforeMove && installed)
    let found = probe.discovery()
    if enabled && configured {
      let respond = try #require(found)
      respond(nil)
      probe.expectReleasedOnce()
    } else {
      #expect(found == nil && probe.checks.withLock { $0 } == 0)
    }
  }

  @Test(arguments: [true, false])
  func reversalCapturesOnlyInstalledProxies(protected: Bool) throws {
    let (left, area) = try frame()
    let full = WindowFrame(WindowID(pid: id.pid, number: 2), area.frame)
    let physical = WindowID(pid: id.pid, number: 3)
    let reverse = try #require(WindowSlide(from: 1, to: 0, order: [0, 1], screen: area))
    // Sample the same reversal on either side of the left window leaving the viewport.
    func sample(_ offset: CGFloat) -> [WindowSlide.Proxy] {
      reverse.proxies(
        from: [full], to: [left],
        continuing: [
          id: left.frame.offsetBy(dx: -offset, dy: 0),
          full.window: full.frame.offsetBy(dx: area.frame.width - offset, dy: 0),
        ])
    }
    let routed = sample(left.frame.maxX - area.frame.minX - 1)
    let installed = sample(left.frame.maxX - area.frame.minX + 1)
    #expect(routed.map(\.start.window) == [full.window, id])
    #expect(installed.map(\.start.window) == [full.window])
    let batch = try #require(
      WindowSnapshots(routed.map(\.start), target: { $0 == full.window ? physical : $0 }))
    let o = SlideOverlay(ordersPanels: false)
    defer { o.cancel() }
    o.setCaptureEnabled(true)
    o.show(
      area, reservedTop: 0, proxies: installed, images: batch, destination: nil,
      reduceMotion: false)
    #expect(o.plates.count == 1)
    let probe = SlideCaptureProbe()
    batch.start(
      using: WindowSnapshots.Source(
        queue: probe.queue, available: probe.available, preflight: { true },
        shareable: { !protected || $0 != physical }, discover: probe.source.discover))
    let found = probe.discovery()
    #expect((found == nil) == protected)
    var requests: [WindowID] = []
    found? { owner, _, done in
      requests.append(owner)
      done(nil)
    }
    #expect(requests == (protected ? [] : [physical]))
    probe.expectReleasedOnce()
  }

  @Test func interruptSamplesMovingAndResizingPlateFromWorker() async throws {
    let (f, area) = try frame()
    let o = SlideOverlay(ordersPanels: false)
    defer { o.cancel() }
    let slide = try #require(WindowSlide(from: 0, to: 1, order: [0, 1], screen: area))
    let goal = CGRect(x: f.frame.minX - 100, y: f.frame.minY + 50, width: 340, height: 260)
    let proxies = slide.proxies(from: [f], to: [WindowFrame(id, goal)])
    o.show(
      area, reservedTop: 20, proxies: proxies, images: nil, destination: nil, reduceMotion: false)
    let layer = try #require(o.plates.first)
    let began = try #require(layer.animation(forKey: "slide")?.beginTime)
    #expect(layer.animation(forKey: "resize")?.beginTime == began)
    #expect(o.presented(at: began)[id] == f.frame)
    let halfway = began + SlideOverlay.duration / 2
    let frames = await Task.detached { o.presented(at: halfway) }.value
    let frame = try #require(frames[id])
    // Core Animation's ease-out passes 68.46% of the distance at half time.
    #expect(abs(frame.minX - (f.frame.minX - 68.46)) < 0.1)
    #expect(abs(frame.minY - (f.frame.minY + 34.23)) < 0.1)
    #expect(abs(frame.width - 308.46) < 0.1)
    #expect(abs(frame.height - 228.46) < 0.1)
    #expect(o.presented(at: began + 1).isEmpty)
    o.requestCancel()
    #expect(o.presented(at: halfway).isEmpty)
  }

  @Test func staticPlateMatchesTransitionPlate() throws {
    let (f, area) = try frame()
    let o = SlideOverlay(ordersPanels: false)
    o.setReservedSource(f)
    let mine = try #require(o.sourcePlate)
    let other = try transitionPlate(o, f, area)
    let a = render(mine)
    let b = render(other)
    #expect(a == b)
    let w = 240
    #expect(alpha(a, 0, 0, width: w) == 0)  // rounded corner is clear
    #expect(alpha(a, w / 2, 80, width: w) > 150)  // body filled
    #expect(alpha(a, w / 2, 1, width: w) > 0)  // edge drawn
    o.setReservedSource(nil)
    o.cancel()
  }

  @Test func appliesAccessibilityStyleAndIcon() throws {
    let (f, area) = try frame()
    let o = SlideOverlay(ordersPanels: false)
    o.setReservedSource(f)
    let slide = try #require(WindowSlide(from: 0, to: 1, order: [0, 1], screen: area))
    o.show(
      area, reservedTop: 0, proxies: slide.proxies(from: [f], to: []), images: nil,
      destination: nil, reduceMotion: true)
    #expect(o.plates.isEmpty)
    let layer = try #require(o.sourcePlate)
    #expect(layer.animationKeys()?.isEmpty != false)
    let ws = NSWorkspace.shared
    #expect(layer.borderWidth == (ws.accessibilityDisplayShouldIncreaseContrast ? 2 : 1))
    let fill = try #require(layer.backgroundColor)
    #expect(abs(fill.alpha - (ws.accessibilityDisplayShouldReduceTransparency ? 1 : 0.84)) < 0.001)
    let icon = try #require(layer.sublayers?.first)
    #expect(icon.contents != nil)
    #expect(icon.bounds.width == 56)  // 35% of the 160-point short side
    #expect(icon.position == CGPoint(x: layer.bounds.midX, y: layer.bounds.midY))
    o.setReservedSource(nil)
  }

  @Test func panelIsExactFrameClickThroughAndHidden() throws {
    let (f, _) = try frame()
    let screen = try #require(NSScreen.screens.first)
    let o = SlideOverlay(ordersPanels: false)
    o.setReservedSource(f)
    let panel = try #require(o.sourcePanel)
    #expect(panel.frame == ScreenArea.flip(f.frame, screen.frame.height))
    #expect(panel.ignoresMouseEvents)
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(panel.isExcludedFromWindowsMenu)
    #expect(panel.collectionBehavior.contains(.ignoresCycle))
    #expect(!panel.hidesOnDeactivate)
    #expect(!panel.isVisible)
    #expect(!panel.isAccessibilityElement())
    o.setReservedSource(nil)
  }

  @Test func survivesSlideCancelAndDurationThenRemoves() async throws {
    let (f, area) = try frame()
    let o = SlideOverlay(ordersPanels: false)
    o.setReservedSource(f)
    _ = try transitionPlate(o, f, area)
    o.cancel()
    o.setCaptureEnabled(false)
    _ = try transitionPlate(o, f, area)
    try await Task.sleep(for: .seconds(SlideOverlay.duration + 0.1))
    #expect(o.plates.isEmpty)  // the slide timer fired
    #expect(o.sourcePanel != nil)
    o.setReservedSource(nil)
    #expect(o.sourcePanel == nil && o.sourcePlate == nil)
  }

  @Test func newFrameReplacesPlate() throws {
    let (f, _) = try frame()
    let o = SlideOverlay(ordersPanels: false)
    o.setReservedSource(f)
    let moved = WindowFrame(id, CGRect(x: 10, y: 20, width: 300, height: 200))
    o.setReservedSource(moved)
    #expect(o.sourcePlate?.bounds.size == moved.frame.size)
    #expect(o.sourcePanel?.frame.size == moved.frame.size)
    o.setReservedSource(nil)
  }
}
