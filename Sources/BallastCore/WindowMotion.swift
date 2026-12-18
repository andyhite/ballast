import CoreGraphics
import Foundation

/// One short, critically damped move. Sample elapsed time, not tick count: a slow app
/// drops intermediate frames rather than stretching the transition.
struct WindowMotion: Sendable {
  static let duration = 0.16
  let start: CGRect
  let goal: CGRect
  let began: Double
  var interval: Double?
  var resize: PendingAnchor?
  var retrying = false

  func frame(at now: Double) -> CGRect {
    let elapsed = now - began
    if elapsed <= 0 { return start }
    if elapsed >= Self.duration { return goal }
    let sample = interval.map { (elapsed / $0).rounded() * $0 } ?? elapsed
    let t = sample / Self.duration
    if t >= 1 { return goal }
    // Normalize the spring's tail so even a display-wide move lands exactly on time.
    let x = 8 * t
    return Self.interpolate(start, goal, by: (1 - (1 + x) * exp(-x)) / (1 - 9 * exp(-8)))
  }

  static func interpolate(_ from: CGRect, _ to: CGRect, by progress: Double) -> CGRect {
    func edge(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * progress).rounded() }
    let x = edge(from.minX, to.minX)
    let y = edge(from.minY, to.minY)
    return CGRect(
      x: x, y: y, width: edge(from.maxX, to.maxX) - x, height: edge(from.maxY, to.maxY) - y)
  }
}

/// Only the presentation layer travels beyond the viewport. These frames are never AX targets.
public struct WindowSlide: Sendable {
  public struct Proxy: Sendable {
    public let start: WindowFrame
    /// Where the proxy ends up; its size changes on the way when a column is resized.
    public let end: CGRect
  }

  public let screen: ScreenArea
  private let direction: CGFloat

  public init?<ID: Equatable>(from: ID?, to: ID?, order: [ID], screen: ScreenArea) {
    guard let from, let to, from != to, let a = order.firstIndex(of: from),
      let b = order.firstIndex(of: to)
    else { return nil }
    direction = a < b ? 1 : -1
    self.screen = screen
  }

  /// Shared columns move just once. Their displacement sets the stride for the rest
  /// of the strip; two distinct Spaces travel the full width of the display.
  public func proxies(
    from before: [WindowFrame], to after: [WindowFrame], continuing seen: [WindowID: CGRect] = [:]
  ) -> [Proxy] {
    func firstIndices(_ tiles: [WindowFrame]) -> [WindowID: Int] {
      Dictionary(tiles.indices.lazy.map { (tiles[$0].window, $0) }, uniquingKeysWith: min)
    }
    var before = before
    var old = firstIndices(before)
    let new = firstIndices(after)
    for (id, frame) in seen {
      if let index = old[id] {
        before[index] = WindowFrame(id, frame)
      } else if new[id] != nil {
        // A reversing slide brings back a proxy whose real window is already parked.
        old[id] = before.count
        before.append(WindowFrame(id, frame))
      }
    }
    var dx = -direction * screen.frame.width
    for (index, tile) in after.enumerated() where new[tile.window] == index {
      if let start = old[tile.window] {
        let delta = tile.frame.minX - before[start].frame.minX
        if delta * direction < 0 {
          dx = delta
          break
        }
      }
    }
    var result: [Proxy] = []
    for (index, tile) in before.enumerated()
    where old[tile.window] == index && tile.frame.intersects(screen.frame) {
      let end = new[tile.window].map { after[$0].frame } ?? tile.frame.offsetBy(dx: dx, dy: 0)
      result.append(Proxy(start: tile, end: end))
    }
    for (index, tile) in after.enumerated()
    where new[tile.window] == index && old[tile.window] == nil {
      guard tile.frame.intersects(screen.frame) else { continue }
      let start = WindowFrame(tile.window, tile.frame.offsetBy(dx: -dx, dy: 0))
      result.append(Proxy(start: start, end: tile.frame))
    }
    return result
  }
}
