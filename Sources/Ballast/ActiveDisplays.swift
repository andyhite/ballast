import BallastCore
import CoreGraphics

/// Reads the active logical displays from macOS for `SetupRecognizer`.
enum ActiveDisplays {
  static func snapshot() -> [DisplayDescriptor] {
    let active = list(CGGetActiveDisplayList)
    // Mirror slaves are online but not active; keep those mirroring an active display.
    let mirrors = list(CGGetOnlineDisplayList).filter {
      !active.contains($0) && active.contains(CGDisplayMirrorsDisplay($0))
    }
    let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
    return (active + mirrors).map { id in
      let bounds = CGDisplayBounds(id)  // y grows downward from the primary's top-left
      let mirrored = CGDisplayMirrorsDisplay(id)
      return DisplayDescriptor(
        id: id,
        isBuiltIn: CGDisplayIsBuiltin(id) != 0,
        frame: DisplayFrame(
          x: bounds.origin.x, y: primaryHeight - bounds.maxY,
          width: bounds.width, height: bounds.height),
        mirrorOf: mirrored == kCGNullDirectDisplay ? nil : mirrored)
    }
  }

  private static func list(
    _ fetch: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?)
      -> CGError
  ) -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    guard fetch(0, nil, &count) == .success, count > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard fetch(count, &ids, &count) == .success else { return [] }
    return Array(ids.prefix(Int(count)))
  }
}
