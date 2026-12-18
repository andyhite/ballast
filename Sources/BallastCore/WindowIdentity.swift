import ApplicationServices

/// Maps an Accessibility window to its WindowServer number. The call is private, so it is
/// resolved at runtime and a macOS without it still launches. Without it no window can be
/// identified safely: nothing is managed, and nothing is guessed from titles.
public struct WindowIdentity<Element>: Sendable {
  public typealias Lookup = @Sendable (Element, inout UInt32) -> AXError

  private let lookup: Lookup?

  /// `lookup` is nil when the call could not be resolved.
  public init(_ lookup: Lookup?) { self.lookup = lookup }

  public var isAvailable: Bool { lookup != nil }

  /// `element`'s window number, asked through `owner`'s gate. Nil when the call is missing,
  /// fails, times out or answers zero. A missing call never asks the gate, so a healthy owner
  /// never cools down for it; a timeout cools the owner down as any other request does.
  public func number(of element: Element, owner: Int32, gate: OwnerGate) -> Int? {
    guard let lookup else { return nil }
    let answer = gate.ask(owner, category: .identity) { () -> Result<UInt32, FrameError> in
      var number: UInt32 = 0
      switch lookup(element, &number) {
      case .success: return .success(number)
      case .cannotComplete: return .failure(.unresponsive)
      default: return .failure(.rejected)
      }
    }
    guard case .success(let number) = answer, number != 0 else { return nil }
    return Int(number)
  }
}

extension SessionStart {
  /// Why nothing is managed when windows cannot be identified.
  public static let unidentifiable =
    "Not managing windows: this version of macOS does not let Ballast identify windows, so "
    + "nothing is tiled, hidden or moved. Records of windows an earlier session hid are kept. "
    + "Show those windows from their apps or the Dock, or quit Ballast."
}
