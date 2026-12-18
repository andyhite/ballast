import AppKit
import SwiftUI
import Testing

@testable import Ballast

@Suite @MainActor struct ColorHexTests {
  @Test(arguments: ["#000000", "#FFFFFF", "#3478F6", "#FF8800", "#010203", "#ff8800", "#a1b2c3"])
  func hexRoundTripsThroughColor(hex: String) throws {
    let color = try #require(NSColor(hex: hex))
    #expect(WindowSettings.hex(Color(nsColor: color)) == hex.uppercased())
  }

  @Test func hexReadsRedGreenBlueInOrder() throws {
    let color = try #require(NSColor(hex: "#3478f6"))
    #expect((color.redComponent * 255).rounded() == 0x34)
    #expect((color.greenComponent * 255).rounded() == 0x78)
    #expect((color.blueComponent * 255).rounded() == 0xF6)
  }

  @Test func hexRejectsWhatIsNotAColor() {
    #expect(NSColor(hex: "#GGGGGG") == nil)
    #expect(NSColor(hex: "") == nil)
  }
}
