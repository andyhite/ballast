import BallastCore
import Foundation
import Testing

@Suite struct BugReportTests {
  @Test func formURLIsTheFixedGitHubForm() {
    let parts = URLComponents(url: BugReport.formURL, resolvingAgainstBaseURL: false)
    #expect(parts?.scheme == "https")
    #expect(parts?.host == "github.com")
    #expect(parts?.path == "/andyhite/ballast/issues/new")
    // Only the template name: no field can carry local text.
    #expect(parts?.queryItems == [URLQueryItem(name: "template", value: "bug_report.yml")])
  }

  @Test func confirmedReportOpensTheFormOnce() {
    var opened: [URL] = []
    let outcome = BugReport.report(
      confirm: { true },
      open: {
        opened.append($0)
        return true
      })
    #expect(outcome == .opened)
    #expect(opened == [BugReport.formURL])
  }

  @Test func cancellingOpensNothing() {
    var opens = 0
    let outcome = BugReport.report(
      confirm: { false },
      open: { _ in
        opens += 1
        return true
      })
    #expect(outcome == .cancelled)
    #expect(opens == 0)
  }

  @Test func browserFailureNamesTheAddressForManualUse() {
    let outcome = BugReport.report(confirm: { true }, open: { _ in false })
    guard case .failed(let message) = outcome else {
      Issue.record("expected failure, got \(outcome)")
      return
    }
    #expect(message.contains(BugReport.formURL.absoluteString))
  }

  @Test func explanationPointsToTheFormAndManualAttachment() {
    let text = BugReport.explanation
    #expect(text.contains("steps to reproduce"))
    #expect(text.contains("expected behavior"))
    #expect(text.contains("actual behavior"))
    #expect(text.contains("Diagnostic Report"))
    #expect(text.contains("attach that file to the issue yourself"))
  }
}
