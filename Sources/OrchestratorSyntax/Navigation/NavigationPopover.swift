import AppKit
import Combine
import OrchestratorUI
import SwiftUI

/// The ⌘-click / ⌘B popup: a name's declarations, then its usages, like
/// JetBrains' "Go to Declaration or Usages". ↑ ↓ move, ↩ or a click opens
/// the place (file + line, the name selected), Esc closes.
@MainActor
final class NavigationPopoverModel: ObservableObject {
    enum State: Equatable {
        case searching(String)
        case result(NavigationResult)
        case message(String)
    }

    struct Row: Identifiable, Equatable {
        enum Kind: Equatable { case header(String), hit(NavigationHit, isDeclaration: Bool) }
        let id: String
        let kind: Kind
    }

    @Published var state: State
    @Published var selected: String?
    private(set) var rows: [Row] = []
    /// The rows' measured columns and the popover's size (fits the content
    /// up to `maxSize`, then scrolls both ways).
    @Published private(set) var layout: NavigationPopoverLayout
    var onOpen: ((NavigationHit) -> Void)?
    var onClose: (() -> Void)?
    /// The app's text scale (the editor's font size over its base).
    let scale: CGFloat
    /// The largest the popover may grow (a share of the editor's screen).
    let maxSize: CGSize

    init(state: State, scale: CGFloat = 1, maxSize: CGSize = CGSize(width: 1200, height: 640)) {
        self.state = state
        self.scale = scale
        self.maxSize = maxSize
        layout = NavigationPopoverLayout(state: state, rows: [], scale: scale, maxSize: maxSize)
    }

    func show(_ result: NavigationResult) {
        var rows: [Row] = []
        if !result.declarations.isEmpty {
            rows.append(Row(id: "h-decl", kind: .header(result.declarations.count == 1 ? "Declaration" : "Declarations · \(result.declarations.count)")))
            rows += result.declarations.map { Row(id: "d-" + $0.id, kind: .hit($0, isDeclaration: true)) }
        }
        let fileCount = Set(result.usages.map(\.path)).count
        let usageTitle = result.usages.isEmpty
            ? "No usages"
            : "Usages · \(result.usages.count)\(result.truncated ? "+" : "")" + (fileCount > 1 ? " in \(fileCount) files" : "")
        rows.append(Row(id: "h-use", kind: .header(usageTitle)))
        rows += result.usages.map { Row(id: "u-" + $0.id, kind: .hit($0, isDeclaration: false)) }
        self.rows = rows
        // Start on the first declaration, else the first usage.
        selected = rows.first { if case .hit = $0.kind { return true } else { return false } }?.id
        layout = NavigationPopoverLayout(state: .result(result), rows: rows, scale: scale, maxSize: maxSize)
        state = .result(result)
    }

    func move(_ delta: Int) {
        let hits = rows.filter { if case .hit = $0.kind { return true } else { return false } }
        guard !hits.isEmpty else { return }
        let index = hits.firstIndex { $0.id == selected } ?? -1
        selected = hits[max(0, min(hits.count - 1, index + delta))].id
    }

    func openSelected() {
        guard let row = rows.first(where: { $0.id == selected }), case .hit(let hit, _) = row.kind else { return }
        onOpen?(hit)
    }
}

struct NavigationPopoverView: View {
    @ObservedObject var model: NavigationPopoverModel

    var body: some View {
        let layout = model.layout
        Group {
            switch model.state {
            case .searching(let name):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding \(name)…").scaledFont(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(14)
            case .message(let text):
                Text(text)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(14)
            case .result(let result):
                list(result, layout: layout)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        // An AppKit popover ignores `presentationBackground`; an opaque
        // ground under the content (clipped to the popover's shape) keeps the
        // code behind from showing through the glass (`solidPopover`).
        .background(AppShellTokens.popoverBackground, in: Rectangle())
    }

    private func list(_ result: NavigationResult, layout: NavigationPopoverLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(result.name).scaledFont(.system(size: 12, weight: .semibold, design: .monospaced))
                if result.isLocal {
                    Text("local").scaledFont(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(NavigationPopoverLayout.stats(result))
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, NavigationPopoverLayout.inset)
            .frame(height: layout.titleHeight)
            Divider()
            // Both ways: long lines scroll sideways rather than truncate.
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.rows) { row in
                            rowView(row, layout: layout).id(row.id)
                        }
                    }
                    .padding(.vertical, NavigationPopoverLayout.listPadding)
                    .frame(width: layout.contentWidth, alignment: .leading)
                }
                .onChange(of: model.selected) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: NavigationPopoverModel.Row, layout: NavigationPopoverLayout) -> some View {
        switch row.kind {
        case .header(let title):
            Text(title)
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, NavigationPopoverLayout.inset)
                .frame(width: layout.contentWidth, height: layout.headerHeight, alignment: .bottomLeading)
        case .hit(let hit, let isDeclaration):
            let isSelected = model.selected == row.id
            HStack(spacing: NavigationPopoverLayout.gap) {
                Image(systemName: isDeclaration ? Self.symbol(for: hit.kind) : "arrow.turn.down.right")
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(isSelected ? Color.white : (isDeclaration ? Color.accentColor : Color.secondary))
                    .frame(width: NavigationPopoverLayout.iconWidth)
                Text(Self.preview(hit, selected: isSelected))
                    .scaledFont(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: layout.previewWidth, alignment: .leading)
                Text(Self.location(hit, selected: isSelected))
                    .scaledFont(.system(size: 11))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: layout.locationWidth, alignment: .leading)
            }
            .padding(.horizontal, NavigationPopoverLayout.inset)
            .frame(width: layout.contentWidth, height: layout.rowHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
                    .padding(.horizontal, 4)
            )
            .contentShape(Rectangle())
            .help(hit.relativePath + ":\(hit.line)")
            .onTapGesture {
                model.selected = row.id
                model.openSelected()
            }
        }
    }

    /// "file.ts:12" then its folder, dimmed.
    private static func location(_ hit: NavigationHit, selected: Bool) -> AttributedString {
        let parts = NavigationPopoverLayout.locationParts(hit)
        var name = AttributedString(parts.name)
        name.foregroundColor = selected ? .white : .primary
        guard !parts.folder.isEmpty else { return name }
        var folder = AttributedString("  " + parts.folder)
        folder.foregroundColor = selected ? Color.white.opacity(0.75) : Color.secondary
        return name + folder
    }

    private static func preview(_ hit: NavigationHit, selected: Bool) -> AttributedString {
        var text = AttributedString(hit.preview)
        text.foregroundColor = selected ? .white : .primary
        let ns = hit.preview as NSString
        if hit.previewMatch.location != NSNotFound, NSMaxRange(hit.previewMatch) <= ns.length,
           let range = Range(hit.previewMatch, in: hit.preview),
           let lower = AttributedString.Index(range.lowerBound, within: text),
           let upper = AttributedString.Index(range.upperBound, within: text) {
            text[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            text[lower..<upper].foregroundColor = selected ? .white : Color(nsColor: SyntaxTheme.color(for: "function") ?? .controlAccentColor)
        }
        return text
    }

    private static func symbol(for kind: String?) -> String {
        switch kind {
        case "function", "method": return "f.cursive"
        case "class", "interface", "type", "enum": return "t.square"
        case "member", "property": return "p.square"
        case "parameter": return "character.cursor.ibeam"
        case "module": return "shippingbox"
        default: return "v.square"
        }
    }
}

/// The popover's content: a hosting view inside a view that takes the
/// keyboard while the popover shows.
final class NavigationPopoverController: NSViewController {
    let model: NavigationPopoverModel
    private var sizeObserver: AnyCancellable?

    init(model: NavigationPopoverModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let host = NSHostingView(rootView: NavigationPopoverView(model: model).textScale(model.scale))
        host.sizingOptions = []
        let container = KeyView(model: model)
        container.addSubview(host)
        host.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.topAnchor.constraint(equalTo: container.topAnchor),
            host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container
        // The popover follows the controller's preferred size: the
        // "Finding…" size first, then the result's.
        preferredContentSize = model.layout.size
        sizeObserver = model.$layout.sink { [weak self] layout in
            guard let self, self.preferredContentSize != layout.size else { return }
            self.preferredContentSize = layout.size
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(view)
    }

    private final class KeyView: NSView {
        let model: NavigationPopoverModel
        init(model: NavigationPopoverModel) {
            self.model = model
            super.init(frame: .zero)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 125: MainActor.assumeIsolated { model.move(1) }     // ↓
            case 126: MainActor.assumeIsolated { model.move(-1) }    // ↑
            case 121: MainActor.assumeIsolated { model.move(10) }    // page down
            case 116: MainActor.assumeIsolated { model.move(-10) }   // page up
            case 36, 76: MainActor.assumeIsolated { model.openSelected() }  // ↩
            case 53: MainActor.assumeIsolated { model.onClose?() }   // esc
            default: super.keyDown(with: event)
            }
        }
    }
}
