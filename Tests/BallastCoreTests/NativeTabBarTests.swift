import ApplicationServices
import Testing

@testable import BallastCore

@Suite struct NativeTabBarTests {
  private func find(
    controls: [String]? = ["toolbar", "bar"], buttons: [String]? = ["a", "b"],
    owner: String? = "window", subrole: String? = "AXTabButton"
  ) -> String? {
    NativeTabBar.find(
      in: "window", children: { $0 == "window" ? controls : buttons },
      string: { element, key in
        switch key {
        case kAXRoleAttribute:
          switch element {
          case "bar", "second": kAXTabGroupRole
          case "toolbar": kAXToolbarRole
          case "a", "b": kAXRadioButtonRole
          case "other": kAXButtonRole
          default: nil
          }
        case kAXSubroleAttribute: subrole
        default: nil
        }
      }, belongs: { _ in owner == "window" })
  }

  @Test func onlyOneDirectTabBarOwnedByTheWindowQualifies() {
    #expect(find() == "bar")
    #expect(find(controls: ["toolbar"]) == nil)
    #expect(find(controls: ["bar", "second"]) == nil)
    #expect(find(owner: "other window") == nil)
    #expect(find(owner: nil) == nil)
  }

  @Test func browserContentDoesNotProveNativeMembership() {
    let tree = ["window": ["web"], "web": ["tabs"], "tabs": ["one", "two"]]
    let bar = NativeTabBar.find(
      in: "window", children: { tree[$0] },
      string: { element, attribute in
        if attribute == kAXSubroleAttribute { return "AXTabButton" }
        switch element {
        case "web": return "AXWebArea"
        case "tabs": return kAXTabGroupRole
        default: return kAXRadioButtonRole
        }
      }, belongs: { _ in true })
    #expect(bar == nil)
  }

  @Test func unreadableOrPartialTreesCannotProveIdentity() {
    #expect(find(controls: nil) == nil)
    #expect(find(controls: ["bar", "unreadable"]) == nil)
    #expect(find(buttons: nil) == nil)
    #expect(find(subrole: nil) == nil)
  }

  @Test func twoDistinctNativeTabButtonsAreRequired() {
    #expect(find(buttons: ["a"]) == nil)
    #expect(find(buttons: ["a", "a"]) == nil)
    #expect(find(buttons: ["a", "other"]) == nil)
    #expect(find(subrole: "AXRadioButton") == nil)
  }
}
