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
  /// Stepper values held until they settle, so a held stepper writes the file once.
  @State private var steps: [WritableKeyPath<Configuration, Int>: Int] = [:]
  @State private var adjustment = SettingsAdjustment()
  @State private var screenAccess = false

  private var shown: Configuration {
    var config = controller.config
    for (field, value) in steps { config[keyPath: field] = value }
    return config
  }

  var body: some View {
    let config = shown
    let border = picked ?? Color(nsColor: config.customBorderColor ?? .controlAccentColor)
    Form {
      Section {
        preview(config, border: border)
        gapControl("Between windows", \.innerGap, value: config.innerGap)
        gapControl("Screen edges", \.outerGap, value: config.outerGap)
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
          value: Binding(get: { width }, set: { steps[\.borderWidth] = $0 }),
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
    .saveWhenSettled(picked, save: saveColor)
    .saveWhenSettled(steps.isEmpty ? nil : steps, adjustment: adjustment, save: saveSteps)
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

  private func saveSteps() {
    let changed = steps.filter { controller.config[keyPath: $0.key] != $0.value }
    steps = [:]
    guard !changed.isEmpty else { return }
    controller.edit { for (field, value) in changed { $0[keyPath: field] = value } }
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
    _ title: String, _ field: WritableKeyPath<Configuration, Int>, value: Int
  ) -> some View {
    let binding = Binding(get: { value }, set: { steps[field] = $0 })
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
