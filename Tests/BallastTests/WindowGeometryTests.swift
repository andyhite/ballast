import Testing

@testable import Ballast

@Suite struct WindowGeometryTests {
  @Test func rejectsUnrepresentableWindowNumbers() {
    #expect(WindowGeometry.frame(of: -1) == nil)
    #expect(WindowGeometry.frame(of: Int(UInt32.max) + 1) == nil)
  }

  @Test func classifiesFullScreenSpaceType() {
    #expect(WindowGeometry.isNativeFullScreen(spaceType: 4, presentation: []))
    #expect(!WindowGeometry.isNativeFullScreen(spaceType: 0, presentation: .fullScreen))
  }

  @Test func fallsBackToPresentationOptions() {
    #expect(WindowGeometry.isNativeFullScreen(spaceType: nil, presentation: .fullScreen))
    #expect(WindowGeometry.isNativeFullScreen(spaceType: -1, presentation: .fullScreen))
    #expect(!WindowGeometry.isNativeFullScreen(spaceType: nil, presentation: []))
  }
}
