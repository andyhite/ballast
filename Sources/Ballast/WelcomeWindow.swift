import AppKit
import BallastCore
import SwiftUI

/// The first-launch guide. Closing it by any route (Skip, Escape, the close button) counts as
/// dismissed; reopening it from the menu never changes the recorded outcome.
@MainActor
final class WelcomeWindow: NSObject, NSWindowDelegate {
  private let introduction: Introduction
  private var window: NSWindow?

  init(introduction: Introduction) { self.introduction = introduction }

  /// Shows the guide, or brings the open one forward. Activating is deliberate: this runs on a
  /// brand-new installation or when the user chose it, never on an ordinary launch.
  func show() {
    if window == nil {
      let hosting = NSHostingController(
        rootView: WelcomeView(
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
  let finish: () -> Void
  let skip: () -> Void
  @State private var step = 0

  private struct Page {
    let symbol: String
    let title: String
    let text: String
  }

  private static let pages = [
    Page(
      symbol: "rectangle.split.2x1", title: "Windows tile themselves",
      text: "Ballast arranges the windows on each Space so they fit the screen without "
        + "overlapping. Open, close or move a window and the others adjust."),
    Page(
      symbol: "menubar.rectangle", title: "Everything lives in the menu bar",
      text: "Ballast has no Dock icon. Look for the split rectangle in the menu bar to "
        + "tile windows, change layouts, open Settings or quit."),
    Page(
      symbol: "square.grid.2x2", title: "Spaces keep work apart",
      text: "Each Space is its own group of windows with its own layout. Switch Spaces from "
        + "the Spaces menu or the Space bar. Windows on other Spaces are hidden, not minimized."),
    Page(
      symbol: "macwindow.on.rectangle", title: "Show All Windows brings everything back",
      text: "If a window seems missing, choose Show All Windows in the menu bar. Reopen this "
        + "guide any time with Welcome Guide in the same menu."),
  ]

  private var last: Bool { step == Self.pages.count - 1 }

  var body: some View {
    let page = Self.pages[step]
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
      Spacer(minLength: 0)
      HStack {
        Text("Step \(step + 1) of \(Self.pages.count)")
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
    .frame(width: 440, height: 280)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Welcome to Ballast")
  }
}
