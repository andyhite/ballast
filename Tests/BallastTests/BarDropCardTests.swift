import AppKit
import BallastCore
import SwiftUI
import Testing

@testable import Ballast

private let drag = WindowID(pid: 10, number: 1)
private let stay = WindowID(pid: 10, number: 2)

private func windows(_ n: Int) -> [WindowID] { (0..<n).map { WindowID(pid: 50, number: $0 + 1) } }

private func miniature(
  count: Int, layout: LayoutName = .stack, dragFloating: Bool = false
) throws -> SpaceMiniature {
  var model = SpaceModel(names: ["Source", "Destination"])
  let (a, b) = (model.spaceOrder[0], model.spaceOrder[1])
  model.adopt(drag, into: a, floating: dragFloating)
  model.adopt(stay, into: a)
  let members = windows(count)
  for w in members { model.adopt(w, into: b) }
  let input = LayoutInput(
    bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), windows: members)
  return try #require(
    SpaceMiniature(
      model: model, dragging: drag, to: b, state: SpaceLayoutState(layout: layout), input: input))
}

private let available = CGRect(x: 0, y: 30, width: 1200, height: 700)
private let button = CGRect(x: 600, y: 4, width: 40, height: 22)

@MainActor
private func render(
  _ m: SpaceMiniature, _ geometry: BarDropGeometry, scale: CGFloat, target: SpaceMiniature.Target?,
  name: String
) throws -> CGImage {
  let caption: String
  switch target {
  case .append: caption = "Append at End"
  case .before: caption = "Insert Before 4 · Terminal — Build results"
  case .after: caption = "Insert After 4 · Terminal — Build results"
  case .exchange: caption = "Swap with 4 · Terminal — Build results"
  case nil: caption = "Choose a tile or append"
  }
  let card = BarDropCard(
    geometry: geometry, space: "Destination with a rather long name", original: m.preview,
    projected: target.flatMap { m.project($0)?.preview }, dragged: drag,
    target: target, caption: caption)
  let renderer = ImageRenderer(content: card)
  renderer.scale = scale
  let image = try #require(renderer.cgImage)
  if let dir = ProcessInfo.processInfo.environment["BALLAST_RENDER_DIR"] {
    let bitmap = NSBitmapImageRep(cgImage: image)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let directory = URL(fileURLWithPath: dir)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appendingPathComponent("\(name)@\(Int(scale))x.png"))
  }
  return image
}

private func pixels(_ image: CGImage) -> [UInt8] {
  let w = image.width
  let h = image.height
  var px = [UInt8](repeating: 0, count: w * h * 4)
  px.withUnsafeMutableBytes {
    let ctx = CGContext(
      data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
  }
  return px
}

private func differs(_ a: CGImage, _ b: CGImage, in rect: CGRect, scale: CGFloat) -> Bool {
  let (pa, pb) = (pixels(a), pixels(b))
  // Independently rasterized antialiased edges can differ by one 8-bit level.
  for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
    let row = y * a.width * 4
    let start = row + Int(rect.minX * scale) * 4
    let end = row + Int(rect.maxX * scale) * 4
    for i in start..<end where abs(Int(pa[i]) - Int(pb[i])) > 1 {
      return true
    }
  }
  return false
}

@MainActor
@Suite struct BarDropCardTests {
  @Test func placementClampsAndAlignsToPixels() throws {
    let centered = try #require(BarDropGeometry(button: button, available: available, scale: 2))
    #expect(centered.frame.midX == button.midX)
    #expect(centered.frame.minY >= button.maxY && centered.frame.minY >= available.minY)
    #expect(available.contains(centered.frame))

    let left = try #require(
      BarDropGeometry(
        button: CGRect(x: -50, y: 4, width: 40, height: 22), available: available, scale: 2))
    #expect(left.frame.minX == available.minX)
    let right = try #require(
      BarDropGeometry(
        button: CGRect(x: 1190, y: 4, width: 40, height: 22), available: available, scale: 2))
    #expect(right.frame.maxX == available.maxX)
    let low = try #require(
      BarDropGeometry(
        button: CGRect(x: 600, y: 900, width: 40, height: 22), available: available, scale: 2))
    #expect(low.frame.maxY == available.maxY)

    let odd = try #require(
      BarDropGeometry(
        button: CGRect(x: 600.3, y: 4.1, width: 40, height: 22),
        available: CGRect(x: 0.2, y: 30.3, width: 1200, height: 700), scale: 2))
    #expect(odd.frame.minX * 2 == (odd.frame.minX * 2).rounded())
    #expect(odd.frame.minY * 2 == (odd.frame.minY * 2).rounded())
    #expect(BarDropGeometry(button: button, available: available, scale: 0) == nil)
  }

  @Test func hitTestingUsesStableMapStripAndNilElsewhere() throws {
    let m = try miniature(count: 4)
    let g = try #require(BarDropGeometry(button: button, available: available, scale: 2))
    let center = CGPoint(x: g.map.midX, y: g.map.midY)
    #expect(g.target(at: center, miniature: m) == m.target(at: center, in: g.map))
    #expect(g.target(at: center, miniature: m) != nil)
    #expect(g.target(at: CGPoint(x: g.strip.midX, y: g.strip.midY), miniature: m) == .append)
    #expect(g.target(at: CGPoint(x: g.frame.midX, y: g.frame.minY + 20), miniature: m) == nil)
    #expect(g.target(at: CGPoint(x: g.frame.minX + 2, y: g.map.midY), miniature: m) == nil)
    #expect(g.target(at: CGPoint(x: g.map.midX, y: g.map.maxY + 1), miniature: m) == nil)
    #expect(g.target(at: CGPoint(x: g.frame.maxX, y: g.frame.midY), miniature: m) == nil)
    #expect(g.target(at: CGPoint(x: g.frame.midX, y: g.frame.minY - 1), miniature: m) == nil)
    #expect(g.map == BarDropGeometry(button: button, available: available, scale: 2)?.map)
  }

  @Test(arguments: [CGFloat(1), 2]) func rendersCrowdedAndEdgeCardsAtScale(scale: CGFloat) throws {
    let crowded = try miniature(count: 12)
    let g = try #require(BarDropGeometry(button: button, available: available, scale: scale))
    let anchor = windows(12)[3]

    let idle = try render(crowded, g, scale: scale, target: nil, name: "crowded-idle")
    #expect(idle.width == Int(g.frame.width * scale) && idle.height == Int(g.frame.height * scale))
    let exchange = try render(
      crowded, g, scale: scale, target: .exchange(anchor), name: "crowded-exchange")
    #expect(differs(idle, exchange, in: g.mapRect, scale: scale))
    #expect(differs(idle, exchange, in: CGRect(x: 200, y: 12, width: 88, height: 44), scale: scale))
    let before = try render(
      crowded, g, scale: scale, target: .before(anchor), name: "crowded-before")
    let after = try render(crowded, g, scale: scale, target: .after(anchor), name: "crowded-after")
    #expect(differs(before, after, in: g.mapRect, scale: scale))

    let append = try render(crowded, g, scale: scale, target: .append, name: "crowded-append")
    #expect(differs(idle, append, in: g.stripRect, scale: scale))
    #expect(!differs(idle, append, in: g.mapRect, scale: scale))

    // Empty destination, floating drag, and an edge-pinned card still draw at exact size.
    let empty = try miniature(count: 0)
    let small = CGRect(x: -220, y: 30, width: 220, height: 166)
    let corner = try #require(
      BarDropGeometry(
        button: CGRect(x: -30, y: 4, width: 30, height: 22), available: small, scale: scale))
    #expect(small.contains(corner.frame))
    let image = try render(empty, corner, scale: scale, target: .append, name: "empty-corner")
    #expect(image.width == Int(small.width * scale))
    let floating = try miniature(count: 3, layout: .floating, dragFloating: true)
    _ = try render(floating, g, scale: scale, target: .append, name: "floating-append")
  }
}
