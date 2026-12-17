import BallastCore
import SwiftUI

/// The identities shown when the gesture or menu started, not a new lookup on release.
struct BarPlacement: Sendable {
  let window: WindowSummary
  let space: SpaceSummary
  let state: ObserverState
  /// The target Space's windows in order, numbered once for the anchors and every caption.
  private let members: [BarWindow]

  init(window: WindowSummary, space: SpaceSummary, state: ObserverState) {
    (self.window, self.space, self.state) = (window, space, state)
    members = SpaceBar.labeled(state.windows.filter { $0.space == space.id })
  }

  var canSwap: Bool {
    state.spaces.first { $0.id == window.space }?.layout != .floating
  }

  var anchors: [BarWindow] {
    guard !window.floating, space.layout != .floating else { return [] }
    let visible = Set(space.preview.map(\.window))
    return members.filter {
      visible.contains($0.id) && !$0.window.floating && $0.window.listed && $0.window.name != nil
    }
  }

  func matches(_ model: SpaceModel) -> Bool {
    for id in [window.space, space.id] {
      guard let current = model.space(id),
        current.windows.elementsEqual(state.windows.lazy.filter { $0.space == id }.map(\.id))
      else { return false }
    }
    return true
  }

  func drop(_ target: SpaceMiniature.Target, in miniature: SpaceMiniature) -> SpaceDrop? {
    if case .exchange = target, !canSwap { return nil }
    return miniature.drop(target) { id in
      state.windows.first { $0.id == id && $0.listed }?.name
    }
  }

  func caption(_ target: SpaceMiniature.Target) -> String {
    let verb: String
    let anchor: WindowID
    switch target {
    case .append: return "Append at End"
    case .before(let id): (verb, anchor) = ("Insert Before", id)
    case .after(let id): (verb, anchor) = ("Insert After", id)
    case .exchange(let id): (verb, anchor) = ("Swap with", id)
    }
    guard let item = members.first(where: { $0.id == anchor }),
      let index = members.firstIndex(of: item)
    else { return verb }
    return "\(verb) \(index + 1) · \(item.label)"
  }
}

struct BarPlacementMenu: View {
  let window: WindowSummary
  let state: ObserverState
  let miniature: @MainActor (BarPlacement) async -> SpaceMiniature?
  let perform: (WindowAction) -> Void

  var body: some View {
    ForEach(state.spaces) { space in
      if space.id != window.space && space.screen != nil {
        let placement = BarPlacement(window: window, space: space, state: state)
        Menu(space.name) {
          option(.append, placement)
          ForEach(placement.anchors) { item in
            Menu(WindowSummary.menuText(item.label)) {
              option(.before(item.id), placement)
              option(.after(item.id), placement)
              if placement.canSwap { option(.exchange(item.id), placement) }
            }
          }
        }
      }
    }
  }

  private func option(_ target: SpaceMiniature.Target, _ placement: BarPlacement) -> some View {
    Button(WindowSummary.menuText(placement.caption(target))) {
      Task {
        guard let miniature = await miniature(placement),
          let drop = placement.drop(target, in: miniature)
        else { return }
        perform(.drop(drop))
      }
    }
  }
}
