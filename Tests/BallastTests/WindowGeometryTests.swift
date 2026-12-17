import Testing

@testable import Ballast

@Suite struct WindowGeometryTests {
  @Test func rejectsUnrepresentableWindowNumbers() {
    #expect(WindowGeometry.frame(of: -1) == nil)
    #expect(WindowGeometry.frame(of: Int(UInt32.max) + 1) == nil)
  }
}
