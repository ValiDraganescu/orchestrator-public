import AppKit
import SwiftUI

/// A row of chips or tabs that scrolls sideways when it doesn't fit and
/// reorders by drag. The dragged item moves live as it passes over the
/// others. While a drag is on, a hot zone at each edge that hides items
/// scrolls toward them, so an item can travel to a spot that is off
/// screen. Edges fade where items hide.
///
/// Sizes itself to its content, up to `maxWidth` (or what the parent
/// offers when nil), and to its content's height.
public struct ReorderableScrollStrip<Item: View>: View {
    let ids: [String]
    let spacing: CGFloat
    let maxWidth: CGFloat?
    /// The item to keep in view (the selected tab): scrolled to whenever it
    /// changes. nil = leave the scroll alone.
    let reveal: String?
    let onReorder: ([String]) -> Void
    let item: (String) -> Item

    @State private var position = ScrollPosition(edge: .leading)
    @State private var offset: CGFloat = 0
    @State private var viewport: CGFloat = 0
    @State private var content: CGSize = .zero
    /// The item being dragged. Cleared by `watchDragEnd` once the mouse
    /// button is up, because a cancelled drag never reaches `performDrop`.
    @State private var dragging: String?
    /// -1 / 1 while the drag sits on the leading / trailing hot zone.
    @State private var autoscroll = 0

    private static var edge: CGFloat { 22 }

    public init(
        ids: [String],
        spacing: CGFloat = 4,
        maxWidth: CGFloat? = nil,
        reveal: String? = nil,
        onReorder: @escaping ([String]) -> Void,
        @ViewBuilder item: @escaping (String) -> Item
    ) {
        self.ids = ids
        self.spacing = spacing
        self.maxWidth = maxWidth
        self.reveal = reveal
        self.onReorder = onReorder
        self.item = item
    }

    private var hiddenLeading: Bool { offset > 1 }
    private var hiddenTrailing: Bool { offset + viewport < content.width - 1 }

    public var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: spacing) {
                ForEach(ids, id: \.self) { id in
                    item(id)
                        .onDrag {
                            dragging = id
                            return NSItemProvider(object: id as NSString)
                        }
                        .onDrop(of: [.plainText], delegate: ItemDrop(target: id, strip: self))
                }
            }
            .scrollTargetLayout()
            // Measured at its own size, whatever height the strip has yet.
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { content = $0 }
        }
        .scrollIndicators(.never)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in offset = x }
        .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.width } action: { _, w in viewport = w }
        .frame(height: content.height)
        .modifier(StripWidth(content: content.width, maxWidth: maxWidth))
        .mask(fade)
        .overlay(alignment: .leading) { if dragging != nil, hiddenLeading { hotZone(-1) } }
        .overlay(alignment: .trailing) { if dragging != nil, hiddenTrailing { hotZone(1) } }
        .task(id: autoscroll) { await runAutoscroll() }
        .onChange(of: reveal, initial: true) { _, id in
            guard let id, dragging == nil else { return }
            withAnimation(.easeOut(duration: 0.15)) { position.scrollTo(id: id) }
        }
        .task(id: dragging) { await watchDragEnd() }
    }

    private var fade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: hiddenLeading ? Self.edge : 0)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: hiddenTrailing ? Self.edge : 0)
        }
    }

    private func hotZone(_ direction: Int) -> some View {
        Color.clear
            .frame(width: Self.edge)
            .contentShape(Rectangle())
            .onDrop(of: [.plainText], delegate: EdgeDrop(direction: direction, strip: self))
    }

    /// Steps the scroll toward the hot zone while the drag rests on it.
    private func runAutoscroll() async {
        guard autoscroll != 0 else { return }
        while !Task.isCancelled, autoscroll != 0 {
            let limit = max(0, content.width - viewport)
            let next = min(max(offset + CGFloat(autoscroll) * 24, 0), limit)
            withAnimation(.linear(duration: 0.08)) { position.scrollTo(x: next) }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }

    /// Polls the mouse button while a drag is on: SwiftUI reports no end
    /// for a drag dropped outside any target.
    private func watchDragEnd() async {
        guard dragging != nil else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            if NSEvent.pressedMouseButtons & 1 == 0 {
                dragging = nil
                autoscroll = 0
                return
            }
        }
    }

    /// Live reorder: the dragged item takes the hovered item's slot.
    fileprivate func hover(over target: String) {
        guard let dragged = dragging, dragged != target,
              let from = ids.firstIndex(of: dragged), let to = ids.firstIndex(of: target) else { return }
        var order = ids
        order.remove(at: from)
        order.insert(dragged, at: to)
        withAnimation(.easeOut(duration: 0.15)) { onReorder(order) }
    }

    fileprivate func endDrag() {
        dragging = nil
        autoscroll = 0
    }

    fileprivate var isDragging: Bool { dragging != nil }
    fileprivate func setAutoscroll(_ value: Int) { autoscroll = value }

    private struct ItemDrop: DropDelegate {
        let target: String
        let strip: ReorderableScrollStrip

        func validateDrop(info: DropInfo) -> Bool { strip.isDragging }
        func dropEntered(info: DropInfo) { strip.hover(over: target) }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool {
            strip.endDrag()
            return true
        }
    }

    private struct EdgeDrop: DropDelegate {
        let direction: Int
        let strip: ReorderableScrollStrip

        func validateDrop(info: DropInfo) -> Bool { strip.isDragging }
        func dropEntered(info: DropInfo) { strip.setAutoscroll(direction) }
        func dropExited(info: DropInfo) { strip.setAutoscroll(0) }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool {
            strip.endDrag()
            return true
        }
    }
}

/// Content width, capped: a fixed cap where the parent can't offer room
/// (a toolbar item), else whatever the parent offers.
private struct StripWidth: ViewModifier {
    let content: CGFloat
    let maxWidth: CGFloat?

    func body(content view: Content) -> some View {
        if let maxWidth {
            view.frame(width: max(0, min(content, maxWidth)))
        } else {
            view.frame(maxWidth: content, alignment: .leading)
        }
    }
}
