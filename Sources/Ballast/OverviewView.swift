import AppKit
import BallastCore
import SwiftUI

struct OverviewView: View {
  @Bindable var picker: OverviewPicker
  let previews: WindowPreviews
  let choose: (OverviewPicker.Row) -> Void
  let cancel: () -> Void
  @FocusState private var searching: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
        TextField("Search windows", text: $picker.query)
          .textFieldStyle(.plain)
          .font(.title3)
          .focused($searching)
          .accessibilityLabel("Search windows and Spaces")
          .accessibilityHint(
            picker.comparing
              ? "Use Up and Down to select a window. Return compares with it. Escape cancels."
              : "Use Up and Down to select a window. Return opens it. Escape cancels.")
        Button("Cancel", action: cancel)
      }
      .padding(16)
      Divider()
      if picker.rows.isEmpty {
        Text(emptyMessage)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        results
      }
    }
    .background(.background)
    .clipShape(RoundedRectangle(cornerRadius: 16))
    .onAppear { searching = true }
    .onChange(of: picker.selection?.id) {
      let label = picker.selection?.label ?? "No matching windows"
      AccessibilityNotification.Announcement(label).post()
    }
  }

  private var emptyMessage: String {
    if !picker.query.isEmpty { return "No matching windows" }
    return picker.comparing ? "No other managed windows" : "No managed windows"
  }

  private struct ScrollTarget: Equatable {
    let query: String
    let index: Int
  }

  private var results: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(picker.rows) { row in
            OverviewButton(
              row: row, previews: previews, selected: row.id == picker.selection?.id,
              choose: { choose(row) })
          }
        }
        .scrollTargetLayout()
        .padding(8)
      }
      .onChange(of: ScrollTarget(query: picker.query, index: picker.index), initial: true) {
        if let id = picker.selection?.id { proxy.scrollTo(id, anchor: .center) }
      }
    }
  }
}

private struct OverviewButton: View {
  let row: OverviewPicker.Row
  let previews: WindowPreviews
  let selected: Bool
  let choose: () -> Void
  @State private var preview: WindowPreview?
  @State private var hovered = false

  var body: some View {
    ZStack(alignment: .top) {
      if row.startsSection { Divider() }
      Button(action: choose) {
        HStack(spacing: 12) {
          image.frame(width: 64, height: 44).accessibilityHidden(true)
            .opacity(row.refusal == nil ? 1 : 0.5)
          VStack(alignment: .leading, spacing: 4) {
            Text(row.item.label).font(.headline)
              .foregroundStyle(row.refusal == nil ? Color.primary : Color.secondary)
            Text(row.context).foregroundStyle(.secondary)
            if let reason = row.reason {
              Text(reason).font(.caption).lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "checkmark").opacity(selected ? 1 : 0)
        }
        .padding(8)
        .contentShape(Rectangle())
        .background(
          selected ? Color.accentColor.opacity(0.2) : Color.primary.opacity(hovered ? 0.07 : 0),
          in: RoundedRectangle(cornerRadius: 8))
      }
      .buttonStyle(.plain)
      .disabled(row.refusal != nil)
      .onHover { hovered = $0 }
      .accessibilityLabel(row.label)
      .accessibilityAddTraits(selected ? .isSelected : [])
      .help(row.label)
    }
    .onAppear { preview = previews.preview(for: row.item.window) }
    .onChange(of: row.item.window) { preview = previews.preview(for: row.item.window) }
    .onDisappear {
      if let preview { previews.discard(preview) }
      preview = nil
    }
  }

  @ViewBuilder private var image: some View {
    if let thumbnail = preview?.thumbnail {
      Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
    } else if let icon = preview?.icon {
      Image(nsImage: icon).resizable().scaledToFit().frame(width: 36, height: 36)
    }
  }
}
