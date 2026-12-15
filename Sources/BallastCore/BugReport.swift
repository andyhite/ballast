import Foundation

/// Report an Issue…: after the user agrees, opens Ballast's GitHub bug form in their browser.
/// The URL is a constant, so no local value (diagnostics, paths, titles) can reach it, and
/// nothing is uploaded or submitted: the user fills in the form and attaches any redacted
/// report themselves.
public enum BugReport {
  public enum Outcome: Equatable, Sendable {
    case opened
    /// The user declined; nothing was opened.
    case cancelled
    /// The browser would not open; the message gives the address to open by hand.
    case failed(String)
  }

  public static let formURL = URL(
    string: "https://github.com/andyhite/ballast/issues/new?template=bug_report.yml")!

  /// What the confirmation tells the user before anything opens.
  public static let explanation =
    "Ballast opens its GitHub issue form in your browser. The form asks for steps to "
    + "reproduce, expected behavior and actual behavior. Ballast sends nothing itself.\n\n"
    + "To include diagnostics, choose Help > Diagnostic Report…, review the text, save it, "
    + "and attach that file to the issue yourself. Skip it if you would rather not."

  /// Asks `confirm`, then `open`. A `false` from `open` means no browser took the URL.
  public static func report(
    confirm: () -> Bool, open: (URL) -> Bool
  ) -> Outcome {
    guard confirm() else { return .cancelled }
    return open(formURL)
      ? .opened : .failed("Ballast couldn't open your browser. Open \(formURL.absoluteString)")
  }
}
