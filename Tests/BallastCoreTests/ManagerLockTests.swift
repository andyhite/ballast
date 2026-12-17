import BallastCore
import Foundation
import Testing

@Suite struct ManagerLockTests {
  private let url = FileManager.default.temporaryDirectory
    .appending(path: "ballast-manager-lock-\(UUID().uuidString)/manager.lock")

  @Test func secondClaimIsRefusedWhileTheFirstIsHeld() {
    let first = ManagerLock(url: url)
    #expect(first != nil)
    #expect(ManagerLock(url: url) == nil)
    withExtendedLifetime(first) {}
  }

  @Test func claimIsFreeAgainOnceTheHolderLetsGo() {
    var first = ManagerLock(url: url)
    #expect(first != nil)
    first = nil
    #expect(ManagerLock(url: url) != nil)
  }

  @Test func exactlyOneOfManyClaimsStartedTogetherWins() async {
    let url = url
    let held = await withTaskGroup(of: ManagerLock?.self) { group in
      for _ in 0..<16 { group.addTask { ManagerLock(url: url) } }
      var held: [ManagerLock] = []
      for await lock in group { if let lock { held.append(lock) } }
      return held
    }
    #expect(held.count == 1)
  }

  @Test func runsWhenTheLockFileCannotBeOpened() {
    #expect(ManagerLock(url: URL(filePath: "/dev/null/manager.lock")) != nil)
  }
}
