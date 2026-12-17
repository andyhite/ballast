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
