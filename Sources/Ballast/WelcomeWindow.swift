import AppKit
import BallastCore
import SwiftUI

/// The first-launch guide. Closing it by any route (Skip, Escape, the close button) counts as
/// dismissed; reopening it from the menu never changes the recorded outcome.
@MainActor
final class WelcomeWindow: NSObject, NSWindowDelegate {
  private let introduction: Introduction
  private unowned let controller: Controller
  private var window: NSWindow?

  init(introduction: Introduction, controller: Controller) {
    self.introduction = introduction
    self.controller = controller
  }

  /// Shows the guide, or brings the open one forward. Activating is deliberate: this runs on a
  /// brand-new installation or when the user chose it, never on an ordinary launch.
  func show() {
    if window == nil {
      let hosting = NSHostingController(
        rootView: WelcomeView(
          controller: controller,
          finish: { [weak self] in
            try? self?.introduction.complete(.finished)
            self?.window?.close()
          },
          skip: { [weak self] in self?.window?.close() }))
      let window = NSWindow(contentViewController: hosting)
      window.title = "Welcome to Ballast"
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.delegate = self
      window.center()
      self.window = window
    }
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) {
    try? introduction.complete(.skipped)
    window = nil
  }
}

private struct WelcomeView: View {
  let controller: Controller
  let finish: () -> Void
  let skip: () -> Void
  @State private var step = 0

  private struct Page {
    let symbol: String
    let title: String
    let text: String
    var action: String? = nil
    var note: String? = nil
  }

  /// The Accessibility page follows the live permission state, so approval shows up by itself.
  private var pages: [Page] {
    let access = controller.gate.guidance
    return [
      Page(
        symbol: "rectangle.split.2x1", title: "Windows tile themselves",
        text: "Ballast arranges the windows on each Space so they fit the screen without "
          + "overlapping. Open, close or move a window and the others adjust."),
      Page(
        symbol: access.action == nil ? "checkmark.shield" : "hand.raised", title: access.title,
        text: access.text, action: access.action, note: AccessGuidance.screenRecording),
      Page(
        symbol: "menubar.rectangle", title: "Everything lives in the menu bar",
        text: "Ballast has no Dock icon. Look for the split rectangle in the menu bar to "
          + "restore window layouts, change layouts, open Settings or quit."),
      Page(
        symbol: "square.grid.2x2", title: "Spaces keep work apart",
        text: "Each Space is its own group of windows with its own layout. Switch Spaces from "
          + "the Spaces menu or the Space bar. Windows on other Spaces are hidden, not minimized."),
      Page(
        symbol: "macwindow.on.rectangle", title: "Quit and reopen if a window goes missing",
        text: "If a window seems missing, choose Quit Ballast in the menu bar and reopen it. "
          + "Reopen this guide any time with Welcome Guide in the same menu, or practise on "
          + "sample windows with Interactive Tutorial.",
        note: "To start Ballast when you log in, turn on Launch at Login in Settings → General. "
          + "It stays off until you do."),
    ]
  }

  var body: some View {
    let pages = pages
    let page = pages[step]
    let last = step == pages.count - 1
    VStack(alignment: .leading, spacing: 16) {
      Image(systemName: page.symbol)
        .font(.system(size: 40))
        .foregroundStyle(.tint)
        .accessibilityHidden(true)
      Text(page.title)
        .font(.title2.bold())
        .accessibilityAddTraits(.isHeader)
      Text(page.text)
        .fixedSize(horizontal: false, vertical: true)
      if let action = page.action {
        Button(action) { controller.grant() }
      }
      if let note = page.note {
        Text(note)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if last {
        Button("Try the Interactive Tutorial") {
          finish()
          controller.showTutorial()
        }
      }
      Spacer(minLength: 0)
      HStack {
        Text("Step \(step + 1) of \(pages.count)")
          .foregroundStyle(.secondary)
        Spacer()
        if !last {
          Button("Skip", action: skip)
            .keyboardShortcut(.cancelAction)
        }
        if step > 0 {
          Button("Back") { step -= 1 }
        }
        if last {
          Button("Get Started", action: finish)
            .keyboardShortcut(.defaultAction)
        } else {
          Button("Next") { step += 1 }
            .keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(24)
    .frame(width: 480, height: 360)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Welcome to Ballast")
  }
}
