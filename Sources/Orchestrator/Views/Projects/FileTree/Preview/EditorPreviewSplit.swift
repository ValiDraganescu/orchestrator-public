import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Editor and Preview side by side: the text on the left, its rendering on
/// the right, split at `EditorViewPreferences.splitFraction` (one ratio for
/// every file, remembered). Drag the divider to resize (committed on
/// release), double-click it to split in half.
struct EditorPreviewSplit<Editor: View, Preview: View>: View {
    @ObservedObject var prefs: EditorViewPreferences
    @ViewBuilder let editor: () -> Editor
    @ViewBuilder let preview: () -> Preview

    @State private var dragFraction: Double?
    private static var space: String { "editorPreviewSplit" }
    private let dividerWidth: CGFloat = 7

    var body: some View {
        GeometryReader { geometry in
            let fraction = dragFraction ?? prefs.splitFraction
            let available = max(0, geometry.size.width - dividerWidth)
            HStack(spacing: 0) {
                editor()
                    .frame(width: available * fraction)
                EditorPreviewDivider(
                    space: Self.space,
                    onDrag: { x in
                        guard geometry.size.width > 0 else { return }
                        dragFraction = min(max(Double(x / geometry.size.width), 0.2), 0.8)
                    },
                    onDragEnd: {
                        if let dragFraction { prefs.setSplitFraction(dragFraction) }
                        dragFraction = nil
                    },
                    onReset: { prefs.setSplitFraction(0.5) }
                )
                .frame(width: dividerWidth)
                preview()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .coordinateSpace(name: Self.space)
    }
}

private struct EditorPreviewDivider: View {
    let space: String
    let onDrag: (CGFloat) -> Void
    let onDragEnd: () -> Void
    let onReset: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack {
            AppShellTokens.contentBackground
            Rectangle()
                .fill(Color.secondary.opacity(hovering ? 0.6 : 0.25))
                .frame(width: 1)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(space))
                .onChanged { onDrag($0.location.x) }
                .onEnded { _ in onDragEnd() }
        )
        .onTapGesture(count: 2, perform: onReset)
        .help("Drag to resize, double-click to split in half")
    }
}
