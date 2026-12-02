import AppKit
import SwiftUI

/// The draggable seam between two workspace panes. Drives a width the
/// parent owns (persisted in `@AppStorage`). `edge` says which side the
/// sized pane is on: `.leading` means dragging right widens it,
/// `.trailing` means dragging left does. Hit area 9pt over a hairline.
struct PaneSplitter: View {
    @Binding var width: CGFloat
    let range: ClosedRange<CGFloat>
    var edge: HorizontalEdge = .leading

    @State private var dragStartWidth: CGFloat?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Divider()
            Rectangle()
                .fill(Color.accentColor.opacity(hovering || dragStartWidth != nil ? 0.35 : 0))
                .frame(width: 2)
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .frame(width: 9)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStartWidth ?? width
                    if dragStartWidth == nil { dragStartWidth = width }
                    let delta = edge == .leading ? value.translation.width : -value.translation.width
                    width = min(max(start + delta, range.lowerBound), range.upperBound)
                }
                .onEnded { _ in dragStartWidth = nil }
        )
    }
}
