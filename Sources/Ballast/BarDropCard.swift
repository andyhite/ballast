import BallastCore
import SwiftUI

/// Where the drop card sits and what each point of it means. All coordinates are SwiftUI
/// panel-local, top-left origin. `map` and the Append strip never move with the proposal,
/// so a hit-test and the pixels under the pointer always agree.
struct BarDropGeometry: Equatable {
  private static let inset: CGFloat = 12
  private static let gap: CGFloat = 6
  private static let stripHeight: CGFloat = 28

  let frame: CGRect
  let map: CGRect
  let mapRect: CGRect
  let stripRect: CGRect

  /// The card centered under `button`, clamped inside `available` (the usable region below
  /// the bar) and pixel aligned. Nil when the card cannot fit or an input is not finite.
  init?(button: CGRect, available: CGRect, scale: CGFloat) {
    guard scale > 0, scale.isFinite, !button.isEmpty, !button.isInfinite,
      !available.isEmpty, !available.isInfinite
    else { return nil }
    func up(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.up) / scale }
    func down(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.down) / scale }
    let size = CGSize(
      width: min(300, down(available.maxX) - up(available.minX)),
      height: min(282, down(available.maxY) - up(available.minY)))
    guard size.width >= 200, size.height >= 150 else { return nil }
    let x = min(
      max(button.midX - size.width / 2, up(available.minX)), down(available.maxX) - size.width)
    let y = min(max(button.maxY + Self.gap, up(available.minY)), down(available.maxY) - size.height)
    frame = CGRect(
      x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale, width: size.width,
      height: size.height)
    let width = size.width - 2 * Self.inset
    stripRect = CGRect(
      x: Self.inset, y: size.height - Self.inset - Self.stripHeight,
      width: width, height: Self.stripHeight)
    mapRect = CGRect(x: Self.inset, y: 64, width: width, height: stripRect.minY - Self.gap - 64)
    map = mapRect.offsetBy(dx: frame.minX, dy: frame.minY)
  }

  var strip: CGRect { stripRect.offsetBy(dx: frame.minX, dy: frame.minY) }

  /// Map points use the original (stable) layout; the strip always appends; header and padding
  /// offer nothing.
  func target(at point: CGPoint, miniature: SpaceMiniature) -> SpaceMiniature.Target? {
    guard frame.contains(point) else { return nil }
    if map.contains(point) { return miniature.target(at: point, in: map) }
    return strip.contains(point) ? .append : nil
  }
}

struct BarDropCard: View {
  let geometry: BarDropGeometry
  let space: String
  let original: [WindowFrame]
  let projected: [WindowFrame]?
  let dragged: WindowID
  let target: SpaceMiniature.Target?
  let caption: String

  private var anchor: WindowID? {
    switch target {
    case .before(let id), .after(let id), .exchange(let id): id
    case .append, nil: nil
    }
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color(nsColor: .windowBackgroundColor))
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.25), lineWidth: 1)
      header
      map
        .frame(width: geometry.mapRect.width, height: geometry.mapRect.height)
        .offset(x: geometry.mapRect.minX, y: geometry.mapRect.minY)
      strip
    }
    .frame(width: geometry.frame.width, height: geometry.frame.height, alignment: .topLeading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("\(space). \(caption)"))
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(space).font(.system(size: 13, weight: .semibold)).lineLimit(1)
          .truncationMode(.middle)
        Text(caption).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.75))
          .lineLimit(2).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      if let projected {
        Canvas { context, size in
          draw(projected, in: context, size: size, incoming: true)
        }
        .frame(width: 64, height: 40)
      }
    }
    .frame(width: geometry.mapRect.width, height: 44, alignment: .topLeading)
    .offset(x: geometry.mapRect.minX, y: 12)
  }

  private var map: some View {
    Canvas { context, size in
      draw(original, in: context, size: size, incoming: false)
      guard let anchor, let rect = original.first(where: { $0.window == anchor })?.frame else {
        return
      }
      let r = tile(rect, size)
      let path = Path(roundedRect: r, cornerRadius: 3)
      switch target {
      case .exchange:
        context.fill(path, with: .color(.accentColor.opacity(0.3)))
        context.stroke(path, with: .color(.accentColor), lineWidth: 2)
      default:
        context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
        context.fill(Path(edgeBar(of: r)), with: .color(.accentColor))
      }
    }
  }

  /// A bar on the anchor's side facing the incoming window in the proposed result; without a
  /// proposal, leading for `before` and trailing for `after`.
  private func edgeBar(of r: CGRect) -> CGRect {
    var isAfter = false
    if case .after = target { isAfter = true }
    var vertical = false
    if let projected, let a = projected.first(where: { $0.window == anchor })?.frame,
      let i = projected.first(where: { $0.window == dragged })?.frame
    {
      let dx = i.midX - a.midX
      let dy = i.midY - a.midY
      vertical = abs(dy) > abs(dx)
      isAfter = vertical ? dy > 0 : dx > 0
    }
    let t = min(5, vertical ? r.height : r.width)
    if vertical {
      return CGRect(x: r.minX, y: isAfter ? r.maxY - t : r.minY, width: r.width, height: t)
    }
    return CGRect(x: isAfter ? r.maxX - t : r.minX, y: r.minY, width: t, height: r.height)
  }

  private var strip: some View {
    let on = target == .append
    return HStack(spacing: 6) {
      Image(systemName: "plus.circle.fill")
      Text("Add to end").font(.system(size: 12, weight: .medium))
    }
    .foregroundStyle(Color.primary.opacity(on ? 1 : 0.75))
    .frame(width: geometry.stripRect.width, height: geometry.stripRect.height)
    .background(
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(Color.accentColor.opacity(on ? 0.25 : 0.06))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .strokeBorder(
          on ? Color.accentColor : Color.primary.opacity(0.4),
          style: StrokeStyle(lineWidth: on ? 2 : 1, dash: on ? [] : [4, 3]))
    )
    .offset(x: geometry.stripRect.minX, y: geometry.stripRect.minY)
  }

  private func tile(_ frame: CGRect, _ size: CGSize) -> CGRect {
    let rect = frame.applying(CGAffineTransform(scaleX: size.width, y: size.height))
    return rect.insetBy(dx: min(1, rect.width / 4), dy: min(1, rect.height / 4))
  }

  private func draw(
    _ frames: [WindowFrame], in context: GraphicsContext, size: CGSize, incoming: Bool
  ) {
    let slate = CGRect(origin: .zero, size: size)
    context.fill(Path(roundedRect: slate, cornerRadius: 4), with: .color(.primary.opacity(0.05)))
    for item in frames {
      let r = tile(item.frame, size)
      let hot = incoming && item.window == dragged
      let path = Path(roundedRect: r, cornerRadius: 2)
      context.fill(path, with: .color(hot ? .accentColor.opacity(0.6) : .primary.opacity(0.12)))
      context.stroke(
        path, with: .color(hot ? .accentColor : .primary.opacity(0.4)), lineWidth: hot ? 2 : 1)
    }
    context.stroke(
      Path(roundedRect: slate.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 4),
      with: .color(.primary.opacity(0.25)), lineWidth: 1)
  }
}
