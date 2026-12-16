import BallastCore
import Foundation
import Testing

@testable import Ballast

@Suite struct DesktopOutlineTests {
  private let original = WindowFrame(
    WindowID(pid: 10, number: 1), CGRect(x: 10, y: 20, width: 500, height: 400))

  @Test func cancelledDragReturnsToMovedWindow() {
    var outline = DesktopOutline()
    let moved = WindowFrame(original.window, original.frame.offsetBy(dx: 80, dy: 20))
    // Ordinary content dragging has no Dock transition.
    #expect(outline.visible(original) == original)
    outline.receive(.enter)
    #expect(outline.visible(original) == nil)
    #expect(outline.visible(moved) == nil)
    outline.receive(.exit)
    #expect(outline.visible(moved) == moved)
  }

  @Test func desktopDropDoesNotRestoreOldFocus() {
    var outline = DesktopOutline()
    let other = WindowFrame(WindowID(pid: 20, number: 2), original.frame)
    outline.receive(.enter)
    #expect(outline.visible(other) == nil)
    #expect(outline.visible(nil) == nil)
    outline.receive(.exit)
    #expect(outline.visible(nil) == nil)
    #expect(outline.visible(other) == other)
  }
}
