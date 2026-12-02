import AppKit
import SwiftUI
import OrchestratorShared
import OrchestratorUI

/// A mark on one head line: a finding anchored there, say.
public struct DiffMark {
    public var color: Color
    public var help: String
    public var isSelected: Bool

    public init(color: Color, help: String, isSelected: Bool) {
        self.color = color
        self.help = help
        self.isSelected = isSelected
    }
}

/// The one diff view: every diff in the app (the Pull Requests workspace,
/// the file viewer's Changes) draws through it, so a change to how diffs
/// look or behave is made once.
///
/// Unified (one column) or split (base left, head right), by the shared
/// `DiffStyle` preference (`DiffStyleToggle` in the caller's header).
/// Hunk rows ("⋯ 12 unchanged lines" + the declaration git names), then
/// lines with old / new gutters, red / green tints and syntax colors
/// (`SyntaxHighlighter`, off the main actor, by the file's language). It
/// soft-wraps or scrolls sideways. A drag selects lines and floats a
/// popover with the caller's actions plus Copy. The caller can mark head
/// lines (`marks`), put a view under one (`below`, e.g. a draft comment),
/// and open a line on double-click. Row frames are tracked (not assumed),
/// so wrapped lines and those views don't break the hit-testing. With a
/// `find` session, the find bar searches the lines (`DiffFinder`; the
/// caller shows the bar with `.findBar(find, pane: .diff)`).
public struct DiffView<Below: View, Actions: View>: View {
    let layout: DiffLayout
    let wraps: Bool
    let fontSize: CGFloat
    /// By head line number.
    let marks: [Int: DiffMark]
    @Binding var selection: DiffSelection?
    /// Scrolls `row` into view at `anchor` on appear and whenever `id`
    /// changes (the selected finding, the opened file).
    let scrollTarget: (id: AnyHashable, row: Int, anchor: UnitPoint)?
    let onTapMark: (Int) -> Void
    /// Double-click on a line row (its index; `DiffLayout.headLine(atRow:)`).
    let onDoubleClick: ((Int) -> Void)?
    /// Under head line `n`.
    let below: (Int) -> Below
    let selectionActions: (DiffSelection) -> Actions
    let find: FindSession?

    public init(
        layout: DiffLayout, wraps: Bool = true, fontSize: CGFloat = 11.5,
        marks: [Int: DiffMark] = [:],
        selection: Binding<DiffSelection?>,
        scrollTarget: (id: AnyHashable, row: Int, anchor: UnitPoint)? = nil,
        find: FindSession? = nil,
        onTapMark: @escaping (Int) -> Void = { _ in },
        onDoubleClick: ((Int) -> Void)? = nil,
        @ViewBuilder below: @escaping (Int) -> Below,
        @ViewBuilder selectionActions: @escaping (DiffSelection) -> Actions
    ) {
        self.layout = layout
        self.wraps = wraps
        self.fontSize = fontSize
        self.marks = marks
        self._selection = selection
        self.scrollTarget = scrollTarget
        self.onTapMark = onTapMark
        self.onDoubleClick = onDoubleClick
        self.below = below
        self.selectionActions = selectionActions
        self.find = find
    }

    @Environment(\.textScale) private var textScale
    @AppStorage(DiffStyle.storageKey) private var style: DiffStyle = .unified
    @StateObject private var finder = DiffFinder()
    /// Where each visible row is, by display row (a `rows` index unified, a
    /// `splitRows` position split), for the drag and the popover. A plain
    /// reference, not observed: a row reporting its frame must not
    /// invalidate the body. As `@State` it did, and with a selection showing
    /// (the popover reads it) every report re-laid the lazy stack, whose
    /// rows reported again: the main thread spun until the app was killed
    /// (stall 2026-10-21 18:36, `DiffView.rowView` in the sample).
    @State private var frames = DiffRowFrames()
    @State private var dragStartRow: Int?
    @State private var viewportWidth: CGFloat = 0
    /// Bumped when this layout's syntax runs arrive (`DiffHighlights`).
    @State private var highlighted: UUID?

    private static var space: String { "diff-view" }
    private static var gutterWidth: CGFloat { 50 }

    private var path: String { layout.path }
    private var isSplit: Bool { style == .split }

    /// The display row (what `frames` and the scroll ids are keyed by)
    /// showing `rows` index `row`.
    private func displayRow(_ row: Int) -> Int {
        isSplit ? (layout.splitPosition[row] ?? row) : row
    }

    /// The `rows` a drag between two display rows covers.
    private func rows(from a: Int, to b: Int) -> ClosedRange<Int>? {
        isSplit ? layout.rows(splitFrom: a, to: b) : min(a, b)...max(a, b)
    }

    /// The bound selection, only while it is this file's and inside its rows.
    private var activeSelection: DiffSelection? {
        guard let selection, selection.path == path, selection.rows.upperBound < layout.rows.count else { return nil }
        return selection
    }

    public var body: some View {
        // Read so the rows redraw once their syntax runs land.
        let _ = highlighted
        ScrollViewReader { proxy in
            ScrollView(wraps ? .vertical : [.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if isSplit {
                        ForEach(Array(layout.splitRows.enumerated()), id: \.element.id) { position, row in
                            splitRowView(row, position: position)
                                .frame(minWidth: wraps ? nil : contentWidth, alignment: .leading)
                                .id(position)
                            if case .pair(_, let right?) = row, let n = layout.rows[right].line?.newNumber {
                                below(n)
                            }
                        }
                    } else {
                        ForEach(layout.rows, id: \.index) { row in
                            rowView(row)
                                .frame(minWidth: wraps ? nil : contentWidth, alignment: .leading)
                                .id(row.index)
                            if case .line(_, let line) = row, let n = line.newNumber {
                                below(n)
                            }
                        }
                    }
                    Spacer(minLength: 80)
                }
                // Another style: other rows, other frames.
                .id(style)
                .coordinateSpace(name: Self.space)
                .overlay(alignment: .topLeading) { selectionPopover }
                .gesture(dragGesture)
                .openLinksOnCommandClick()
            }
            .onAppear { scroll(proxy, animated: false) }
            // The rows are rebuilt for the other style: back to the target.
            .onChange(of: style) { _, _ in DispatchQueue.main.async { scroll(proxy, animated: false) } }
            .onChange(of: scrollTarget?.id) { _, _ in scroll(proxy, animated: true) }
            .onChange(of: finder.scrollRequest?.token) { _, _ in
                guard let row = finder.scrollRequest?.row else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(displayRow(row), anchor: .center) }
            }
        }
        .onChange(of: style) { _, _ in frames.removeAll() }
        .onAppear { attachFinder() }
        .onChange(of: find.map(ObjectIdentifier.init)) { _, _ in attachFinder() }
        .onChange(of: layout.id) { _, _ in finder.layoutDidChange(layout) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        .background(Color.black.opacity(0.18), in: Rectangle())
        .task(id: layout.id) { await highlight() }
    }

    /// Not wrapping: every row as wide as the longest line, so the tints
    /// reach the same edge; split, both sides as wide as the longest line.
    private var contentWidth: CGFloat {
        isSplit ? halfWidth * 2 + 1 : max(viewportWidth, Self.gutterWidth * 2 + 16 + textWidth + 40)
    }

    private var textWidth: CGFloat { CGFloat(layout.widestLine) * fontSize * textScale * 0.62 }

    /// One side of the split view: half the pane wrapping, else at least
    /// the longest line.
    private var halfWidth: CGFloat {
        let half = max(0, (viewportWidth - 1) / 2)
        return wraps ? half : max(half, Self.gutterWidth + 16 + textWidth + 40)
    }

    // MARK: Rows

    @ViewBuilder
    private func rowView(_ row: DiffLayout.Row) -> some View {
        switch row {
        case .hunk(_, let header, let section, let hidden):
            DiffHunkRow(header: header, section: section, hidden: hidden, fontSize: fontSize)
                .onTapGesture { selection = nil }
        case .line(let index, let line):
            let mark = line.newNumber.flatMap { marks[$0] }
            lineRow(line, index: index, numbers: [line.oldNumber, line.newNumber], mark: mark)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.rows[index] = $0 }
        }
    }

    /// Base line left, head line right, the same height; a hunk across both.
    @ViewBuilder
    private func splitRowView(_ row: DiffLayout.SplitRow, position: Int) -> some View {
        switch row {
        case .hunk(let index):
            if case .hunk(_, let header, let section, let hidden) = layout.rows[index] {
                DiffHunkRow(header: header, section: section, hidden: hidden, fontSize: fontSize)
                    .onTapGesture { selection = nil }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.rows[position] = $0 }
            }
        case .pair(let left, let right):
            HStack(spacing: 0) {
                side(left, isHead: false)
                Rectangle().fill(AppShellTokens.cardStroke).frame(width: 1)
                side(right, isHead: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.rows[position] = $0 }
        }
    }

    /// One side of a split pair: the base (old number) or the head (new
    /// number, where marks sit); blank when the other side has no partner.
    @ViewBuilder
    private func side(_ index: Int?, isHead: Bool) -> some View {
        Group {
            if let index, let line = layout.rows[index].line {
                let mark = isHead ? line.newNumber.flatMap { marks[$0] } : nil
                lineRow(line, index: index, numbers: [isHead ? line.newNumber : line.oldNumber], mark: mark)
            } else {
                DiffLineRow(line: nil, numbers: [nil], text: AttributedString(), mark: nil, isSelected: false,
                            wraps: wraps, fontSize: fontSize, gutterWidth: Self.gutterWidth)
            }
        }
        .frame(width: halfWidth > 0 ? halfWidth : nil, alignment: .leading)
        .frame(maxWidth: halfWidth > 0 ? nil : .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func lineRow(_ line: FileDiff.Line, index: Int, numbers: [Int?], mark: DiffMark?) -> some View {
        let selected = activeSelection?.rows.contains(index) ?? false
        return DiffLineRow(
            line: line, numbers: numbers, text: attributed(line, row: index), mark: mark, isSelected: selected,
            wraps: wraps, fontSize: fontSize, gutterWidth: Self.gutterWidth)
            // Only when the caller opens lines: a double-tap recogniser
            // would delay every single tap.
            .gesture(TapGesture(count: 2).onEnded { onDoubleClick?(index) }, including: onDoubleClick == nil ? .subviews : .all)
            .onTapGesture {
                if mark != nil, let n = line.newNumber { onTapMark(n) }
            }
    }

    private func attachFinder() {
        finder.layout = layout
        let selection = $selection
        finder.originRow = { selection.wrappedValue?.rows.lowerBound }
        guard let find else { return }
        finder.session = find
        find.register(finder, for: .diff)
    }

    /// The line's text: syntax colors, links, then find matches over them.
    private func attributed(_ line: FileDiff.Line, row: Int) -> AttributedString {
        var text = colored(line, row: row)
        for (range, current) in finder.byRow[row] ?? [] {
            if let range = Range(range, in: text) {
                text[range].backgroundColor = Color(nsColor: current ? FindColors.current : FindColors.match)
                if current { text[range].foregroundColor = Color(nsColor: FindColors.currentText) }
            }
        }
        return text
    }

    private func colored(_ line: FileDiff.Line, row: Int) -> AttributedString {
        var text = AttributedString(line.text.isEmpty ? " " : line.text)
        // Web addresses open on ⌘-click (`openLinksOnCommandClick`).
        for link in LinkDetector.links(in: line.text) {
            if let range = Range(link.range, in: text) {
                text[range].link = link.url
                // Not the accent tint links get: the syntax colors below win.
                text[range].foregroundColor = Color(nsColor: SyntaxTheme.text)
                text[range].underlineStyle = Text.LineStyle(pattern: .dot, color: Color.secondary.opacity(0.6))
            }
        }
        // Preloaded or seen before: colored from the first frame.
        guard let runs = DiffHighlights.shared.cached(layout)?[row] else { return text }
        let ns = line.text as NSString
        for run in runs where run.range.upperBound <= ns.length {
            if let range = Range(NSRange(location: run.range.lowerBound, length: run.range.count), in: text),
               let color = SyntaxTheme.color(for: run.name) {
                text[range].foregroundColor = Color(nsColor: color)
            }
        }
        return text
    }

    /// The file's language colors every line (removed and added parse
    /// together: close enough to color them right), off the main actor,
    /// unless a preload already did.
    private func highlight() async {
        guard DiffHighlights.shared.cached(layout) == nil else { return }
        let layout = layout
        await Task.detached(priority: .userInitiated) { _ = DiffHighlights.shared.prewarm(layout) }.value
        guard !Task.isCancelled else { return }
        highlighted = layout.id
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if dragStartRow == nil {
                    dragStartRow = rowIndex(at: value.startLocation) ?? -1
                }
                guard let start = dragStartRow, start >= 0 else { return }
                let end = rowIndex(at: value.location) ?? start
                if let rows = rows(from: start, to: end) { selection = DiffSelection(path: path, rows: rows) }
            }
            .onEnded { value in
                if dragStartRow == -1 {
                    selection = nil
                } else if let start = dragStartRow, let end = rowIndex(at: value.location) ?? Optional(start),
                          let rows = rows(from: start, to: end) {
                    selection = DiffSelection(path: path, rows: rows)
                }
                dragStartRow = nil
            }
    }

    /// The display row under a point, by the frames the visible rows reported.
    private func rowIndex(at point: CGPoint) -> Int? {
        frames.rows.first { _, frame in point.y >= frame.minY && point.y < frame.maxY }?.key
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let target = scrollTarget else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(displayRow(target.row), anchor: target.anchor) }
        } else {
            proxy.scrollTo(displayRow(target.row), anchor: target.anchor)
        }
    }

    // MARK: Selection popover

    @ViewBuilder
    private var selectionPopover: some View {
        if let selection = activeSelection, let frame = frames.rows[displayRow(selection.rows.upperBound)] {
            HStack(spacing: AppShellTokens.paddingS) {
                Text(selection.label(in: layout))
                    .scaledFont(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                selectionActions(selection)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selection.plainText(in: layout), forType: .string)
                }
                IconButton(symbol: "xmark", help: "Clear selection", size: 9) { self.selection = nil }
            }
            .controlSize(.small)
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                    .fill(AppShellTokens.toastBackground)
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                    .stroke(AppShellTokens.cardStroke, lineWidth: 1)
            )
            .offset(x: Self.gutterWidth * 2 + 16, y: frame.maxY + 4)
            .transition(.opacity)
        }
    }
}

/// The visible rows' frames, written as rows lay out and read on demand.
final class DiffRowFrames {
    var rows: [Int: CGRect] = [:]

    func removeAll() { rows = [:] }
}

extension DiffView where Below == EmptyView {
    /// No views under lines.
    public init(
        layout: DiffLayout, wraps: Bool = true, fontSize: CGFloat = 11.5,
        selection: Binding<DiffSelection?>,
        scrollTarget: (id: AnyHashable, row: Int, anchor: UnitPoint)? = nil,
        find: FindSession? = nil,
        onDoubleClick: ((Int) -> Void)? = nil,
        @ViewBuilder selectionActions: @escaping (DiffSelection) -> Actions
    ) {
        self.init(
            layout: layout, wraps: wraps, fontSize: fontSize, selection: selection,
            scrollTarget: scrollTarget, find: find, onDoubleClick: onDoubleClick,
            below: { _ in EmptyView() }, selectionActions: selectionActions)
    }
}

extension View {
    /// A `Text` link opens in the browser only on ⌘-click; a plain click
    /// stays a click on the text (selecting, double-click to open a line).
    func openLinksOnCommandClick() -> some View {
        environment(\.openURL, OpenURLAction { url in
            guard NSEvent.modifierFlags.contains(.command) else { return .discarded }
            NSWorkspace.shared.open(url)
            return .handled
        })
    }
}
