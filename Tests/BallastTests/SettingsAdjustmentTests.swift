import AppKit
import Testing

@testable import Ballast

@MainActor
@Suite struct SettingsAdjustmentTests {
  @Test func keyboardEditingEndsDoNotCommitEachStep() {
    let input = SettingsAdjustment()
    var writes: [Int] = []
    for value in 14...44 {
      input.keyChanged(.rightArrow, down: true)
      input.sliderEditing(true, mouseDown: false) { writes.append(value) }
      #expect(!input.dragging)
      input.sliderEditing(false, mouseDown: false) { writes.append(value) }
      #expect(input.isHeld(mouseDown: false))
    }
    #expect(writes.isEmpty)
    input.keyChanged(.rightArrow, down: false)
    #expect(!input.isHeld(mouseDown: false))
  }

  @Test func mouseHoldBlocksSettlingEvenWhenStepsStopAtTheLimit() {
    let input = SettingsAdjustment()
    #expect(input.isHeld(mouseDown: true))
    #expect(!input.isHeld(mouseDown: false))
  }

  @Test func mouseSliderCommitsTheLastValueOnRelease() {
    let input = SettingsAdjustment()
    var writes: [Int] = []
    input.sliderEditing(true, mouseDown: true) { writes.append(25) }
    #expect(input.dragging)
    #expect(writes.isEmpty)
    input.sliderEditing(false, mouseDown: false) { writes.append(44) }
    #expect(!input.dragging)
    input.sliderEditing(false, mouseDown: false) { writes.append(45) }
    #expect(writes == [44])
  }

  @Test func losingFocusReleasesAnArrowEvenWithoutKeyUp() {
    let input = SettingsAdjustment()
    input.keyChanged(.leftArrow, down: true)
    #expect(input.isHeld(mouseDown: false))
    input.reset()
    #expect(!input.isHeld(mouseDown: false))
  }
}
