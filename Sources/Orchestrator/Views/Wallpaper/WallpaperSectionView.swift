import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorUI

/// One section of the helper's controls: the wallpaper picker as tiles,
/// everything else as rows of a card.
struct WallpaperSectionView: View {
    let section: WallpaperWire.Section
    let send: (String, String) -> Void
    let delete: (WallpaperDeletion) -> Void

    /// The control that picks the wallpaper: drawn as picture tiles.
    static let sceneID = "scene"

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text(section.title)
                .scaledFont(.headline)
            if let scenes = section.controls.first(where: { $0.id == Self.sceneID && $0.kind == .choice }) {
                WallpaperScenePicker(control: scenes) { send(scenes.id, $0) }
            }
            let rows = section.controls.enumerated().filter { !($0.element.id == Self.sceneID && $0.element.kind == .choice) }
            if !rows.isEmpty {
                Card {
                    ForEach(rows, id: \.offset) { index, control in
                        WallpaperControlRow(control: control, send: send, delete: delete)
                            .padding(.horizontal, AppShellTokens.paddingXL)
                            .padding(.vertical, AppShellTokens.paddingL)
                            .overlay(alignment: .bottom) {
                                if index != rows.last?.offset { Divider().opacity(0.35) }
                            }
                    }
                }
            }
        }
    }
}

/// The wallpapers as tiles with a still of each (`WallpaperThumbnails`).
struct WallpaperScenePicker: View {
    let control: WallpaperWire.Control
    let pick: (String) -> Void
    @ObservedObject private var thumbnails = WallpaperThumbnails.shared

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: AppShellTokens.paddingL)], alignment: .leading, spacing: AppShellTokens.paddingL) {
            ForEach(control.choices) { choice in
                let selected = choice.value == control.value
                Button { pick(choice.value) } label: {
                    VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                        tile(thumbnails.images[choice.value])
                            .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : AppShellTokens.cardStroke, lineWidth: selected ? 2.5 : AppShellTokens.cardStrokeWidth))
                        Text(choice.title)
                            .scaledFont(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.primary : AppShellTokens.secondaryInk)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .onAppear { thumbnails.ensure(control.choices.map(\.value)) }
    }

    private func tile(_ image: NSImage?) -> some View {
        Color.black
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
    }
}
