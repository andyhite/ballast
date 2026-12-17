import AppKit
import BallastCore
import SwiftUI

extension NSColor {
  /// A `#RRGGBB` string as an sRGB colour; nil when it isn't one.
  convenience init?(hex: String) {
    guard let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
    self.init(
      srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
      blue: CGFloat(value & 255) / 255, alpha: 1)
  }
}

extension Configuration {
  var customBorderColor: NSColor? { borderColor.flatMap { NSColor(hex: $0) } }
}

struct WindowSettings: View {
  let controller: Controller
  /// Held locally so dragging in the color panel writes the file once, after it settles.
  @State private var picked: Color?
  @State private var screenAccess = false

  var body: some View {
    let config = controller.config
    let border = picked ?? Color(nsColor: config.customBorderColor ?? .controlAccentColor)
    Form {
      Section {
        preview(config, border: border)
        gapControl("Between windows", value: config.innerGap) { $0.setInnerGap($1) }
        gapControl("Screen edges", value: config.outerGap) { $0.setOuterGap($1) }
      } header: {
        Text("Window Gaps")
      }
      Section {
        LabeledContent("Color") {
          HStack {
            ColorPicker(
              "Border color", selection: Binding(get: { border }, set: { picked = $0 }),
              supportsOpacity: false
            )
            .labelsHidden()
            Button("Use System Accent") {
              picked = nil
              controller.edit { $0.borderColor = nil }
            }
            .disabled(config.borderColor == nil && picked == nil)
          }
        }
        let width = config.borderWidth
        Stepper(
          value: Binding(
            get: { width }, set: { v in controller.edit { $0.borderWidth = v } }),
          in: Configuration.borderWidthRange
        ) {
          HStack {
            Text("Thickness")
            Spacer()
            Text("\(width) pt").monospacedDigit().foregroundStyle(.secondary)
          }
        }
        .accessibilityLabel("Border thickness")
        .accessibilityValue("\(width) points")
      } header: {
        Text("Active Window Border")
      } footer: {
        Text("Drop targets keep the system accent color. Increase Contrast widens the border.")
      }
      Section {
        Toggle(
          "Use Window Snapshots",
          isOn: Binding(
            get: { config.windowSnapshots },
            set: { on in
              controller.edit { $0.windowSnapshots = on }
              if on && controller.config.windowSnapshots {
                screenAccess = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
              }
            }))
        if config.windowSnapshots {
          if screenAccess {
            Label("Screen Recording is allowed.", systemImage: "checkmark.circle")
              .foregroundStyle(.secondary)
          } else {
            Label(
              "Ballast is using app icons. Allow Screen Recording and reopen Ballast if prompted.",
              systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.secondary)
            Button("Open Screen Recording Settings") {
              if let url = URL(
                string:
                  "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
              {
                NSWorkspace.shared.open(url)
              }
            }
          }
        }
      } header: {
        Text("Space and Scrolling Animations")
      } footer: {
        Text("Snapshots need Screen Recording and stay in memory. Otherwise you’ll see app icons.")
      }
    }
    .task(id: picked) {
      guard picked != nil else { return }
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      saveColor()
    }
    .onDisappear(perform: saveColor)
    .onAppear(perform: refreshScreenAccess)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in refreshScreenAccess() }
  }

  private func refreshScreenAccess() {
    screenAccess = controller.config.windowSnapshots && CGPreflightScreenCaptureAccess()
  }

  private func saveColor() {
    guard let picked else { return }
    self.picked = nil
    guard let hex = Self.hex(picked), hex != controller.config.borderColor else { return }
    controller.edit { $0.borderColor = hex }
  }

  private func preview(_ config: Configuration, border: Color) -> some View {
    let inner = CGFloat(config.innerGap) / 2
    return HStack(spacing: inner) {
      tile(selected: true, border: border, width: CGFloat(config.borderWidth))
      VStack(spacing: inner) {
        tile(selected: false, border: border, width: 0)
        tile(selected: false, border: border, width: 0)
      }
    }
    .padding(CGFloat(config.outerGap) / 2)
    .frame(width: 224, height: 126)
    .background(.quaternary)
    .clipShape(.rect(cornerRadius: 9))
    .frame(maxWidth: .infinity)
    .padding(.vertical, 8)
    .accessibilityHidden(true)
  }

  private func tile(selected: Bool, border: Color, width: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: 6)
      .fill(.background.opacity(0.7))
      .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 1) }
      .overlay {
        if selected { RoundedRectangle(cornerRadius: 6).strokeBorder(border, lineWidth: width) }
      }
  }

  private func gapControl(
    _ title: String, value: Int, set: @escaping (inout Configuration, Int) -> Void
  ) -> some View {
    let binding = Binding(get: { value }, set: { v in controller.edit { set(&$0, v) } })
    return Stepper(value: binding, in: Configuration.gapRange) {
      HStack {
        Text(title)
        Spacer()
        Text("\(value) pt").monospacedDigit().foregroundStyle(.secondary)
      }
    }
    .accessibilityLabel(title)
    .accessibilityValue("\(value) points")
  }

  static func hex(_ color: Color) -> String? {
    guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    func byte(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
    return String(
      format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
  }
}
