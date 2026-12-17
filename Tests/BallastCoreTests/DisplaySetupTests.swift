import BallastCore
import Testing

private func display(
  _ id: UInt32, builtIn: Bool = false, x: Double = 0, y: Double = 0,
  w: Double = 1920, h: Double = 1080, mirrorOf: UInt32? = nil
) -> DisplayDescriptor {
  DisplayDescriptor(
    id: id, isBuiltIn: builtIn, frame: DisplayFrame(x: x, y: y, width: w, height: h),
    mirrorOf: mirrorOf)
}

private func recognized(_ displays: [DisplayDescriptor]) throws -> DisplayPlacement {
  guard case .recognized(let placement) = SetupRecognizer.recognize(displays) else {
    throw Unrecognized()
  }
  return placement
}

private struct Unrecognized: Error {}

@Suite struct DisplaySetupTests {
  @Test func recognizesTheFourTargetShapes() throws {
    let builtIn = display(1, builtIn: true, w: 1512, h: 982)
    let left = display(2, x: -1920)
    let right = display(3, x: 1512)

    #expect(try recognized([builtIn]).setup == DisplaySetup(hasBuiltIn: true, externalCount: 0))
    #expect(try recognized([left]).setup == DisplaySetup(hasBuiltIn: false, externalCount: 1))
    #expect(
      try recognized([left, right]).setup == DisplaySetup(hasBuiltIn: false, externalCount: 2))
    #expect(
      try recognized([builtIn, right]).setup == DisplaySetup(hasBuiltIn: true, externalCount: 1))
  }

  @Test func enumerationOrderDoesNotMatter() throws {
    let builtIn = display(1, builtIn: true, w: 1512, h: 982)
    let left = display(2, x: -1920)
    let right = display(3, x: 1512)
    let expected = try recognized([builtIn, left, right])
    #expect(expected.displays[.builtIn] == 1)
    #expect(expected.displays[.external(1)] == 2)
    #expect(expected.displays[.external(2)] == 3)
    #expect(try recognized([right, builtIn, left]) == expected)
    #expect(try recognized([left, right, builtIn]) == expected)
  }

  @Test func identicalMonitorsAreToldApartByPosition() throws {
    let a = display(10, x: 0)
    let b = display(11, x: 1920)
    #expect(try recognized([a, b]).displays == [.external(1): 10, .external(2): 11])
    #expect(try recognized([b, a]).displays == [.external(1): 10, .external(2): 11])
  }

  @Test func replacedHardwareKeepsTheSetupAndRoles() throws {
    let before = try recognized([display(1, builtIn: true), display(2, x: 1920)])
    let after = try recognized([display(1, builtIn: true), display(900, x: 1920)])
    #expect(before.setup == after.setup)
    #expect(before.setup.key == after.setup.key)
    #expect(after.displays[.external(1)] == 900)
  }

  @Test func negativeOriginsSortBeforeNonNegative() throws {
    let placement = try recognized([
      display(1, builtIn: true, x: 0, y: 0),
      display(2, x: 1512), display(3, x: -2560, y: -300, w: 2560, h: 1440),
    ])
    #expect(placement.displays[.external(1)] == 3)
    #expect(placement.displays[.external(2)] == 2)
  }

  @Test func stackedScreensGoTopToBottom() throws {
    let top = display(2, x: 0, y: 1080)
    let bottom = display(3, x: 0, y: 0)
    #expect(try recognized([bottom, top]).displays == [.external(1): 2, .external(2): 3])
    let below = display(4, x: 0, y: -1080)
    #expect(try recognized([below, bottom]).displays == [.external(1): 3, .external(2): 4])
  }

  @Test func leftToRightOutranksTopToBottom() throws {
    let highRight = display(2, x: 1920, y: 1080)
    let lowLeft = display(3, x: 0, y: 0)
    #expect(try recognized([highRight, lowLeft]).displays == [.external(1): 3, .external(2): 2])
  }

  @Test func mirroredDisplaysCountOnce() throws {
    let builtIn = display(1, builtIn: true)
    let mirror = display(2, mirrorOf: 1)
    let placement = try recognized([builtIn, mirror])
    #expect(placement.setup == DisplaySetup(hasBuiltIn: true, externalCount: 0))
    #expect(placement.displays == [.builtIn: 1])

    let externalMaster = display(5, x: 0)
    let builtInMirror = display(6, builtIn: true, mirrorOf: 5)
    #expect(
      try recognized([externalMaster, builtInMirror]).setup
        == DisplaySetup(hasBuiltIn: true, externalCount: 0))

    let twoExternals = try recognized([display(7), display(8, mirrorOf: 7), display(9, x: 1920)])
    #expect(twoExternals.setup == DisplaySetup(hasBuiltIn: false, externalCount: 2))
  }

  @Test func resolutionChangesKeepTheSetup() throws {
    let low = try recognized([display(1, builtIn: true, w: 1280, h: 800), display(2, x: 1280)])
    let high = try recognized([display(1, builtIn: true, w: 1728, h: 1117), display(2, x: 1728)])
    #expect(low == high)
    #expect(low.setup.key == high.setup.key)
  }

  @Test func clamshellDiffersFromOpenLidAtEqualCounts() throws {
    let openLid = try recognized([display(1, builtIn: true), display(2, x: 1512)]).setup
    let clamshell = try recognized([display(2, x: 0), display(3, x: 1920)]).setup
    #expect(openLid.externalCount == 1 && clamshell.externalCount == 2)
    #expect(openLid != clamshell)
    #expect(openLid.key != clamshell.key)

    let clamshellOne = try recognized([display(2)]).setup
    let openLidOne = try recognized([display(1, builtIn: true), display(2, x: 1512)]).setup
    #expect(clamshellOne.externalCount == openLidOne.externalCount)
    #expect(clamshellOne != openLidOne)
  }

  @Test func keysCarryNoHandlesOrBounds() throws {
    #expect(DisplaySetup(hasBuiltIn: true, externalCount: 1).key == "builtin:1|external:1")
    #expect(DisplaySetup(hasBuiltIn: false, externalCount: 2).key == "builtin:0|external:2")
  }

  @Test func rolesListBuiltInFirst() throws {
    #expect(
      DisplaySetup(hasBuiltIn: true, externalCount: 2).roles
        == [.builtIn, .external(1), .external(2)])
    #expect(DisplaySetup(hasBuiltIn: false, externalCount: 1).roles == [.external(1)])
  }

  @Test func negativeCountsHaveNoExternalRoles() {
    #expect(DisplaySetup(hasBuiltIn: true, externalCount: -1).roles == [.builtIn])
    #expect(DisplaySetup(hasBuiltIn: false, externalCount: .min).roles.isEmpty)
  }

  @Test func emptySnapshotSuspendsPlacement() throws {
    #expect(SetupRecognizer.recognize([]) == .suspended)
  }
}
