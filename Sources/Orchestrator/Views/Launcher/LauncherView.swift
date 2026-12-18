import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The launcher's content: the field, the rows in sections, a key footer.
///
///   ┌ ⌕ left ha                                             ┐
///   │ RESULTS                                               │
///   │ ▣ Left Half            Window Management        ⌃⌥←  │
///   │ FILES                                                 │
///   │ ▤ left-hand.png        ~/Pictures               File  │
///   └ ↵ Run    esc Close                                    ┘
///
/// Keys come from `LauncherController`'s monitor; the field only edits the text.
struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    let onActivate: (LauncherRow, Bool) -> Void

    static let size = CGSize(width: 720, height: 474)
    static let cornerRadius: CGFloat = 20

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .scaledFont(.system(size: 20, weight: .medium))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                LauncherField(text: $model.query, placeholder: "Search apps and files, calculate, arrange windows", focusTick: model.focusTick)
                if model.searchingFiles { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 18)
            .frame(height: 58)
            Divider()
            results
            Divider()
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .glassPanel(cornerRadius: Self.cornerRadius)
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.sections) { section in
                        Text(section.title.uppercased())
                            .scaledFont(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .padding(.horizontal, 18)
                            .padding(.top, 10)
                            .padding(.bottom, 4)
                        ForEach(section.rows) { row in
                            LauncherRowView(row: row, selected: row.id == model.selection)
                                .id(row.id)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    model.selection = row.id
                                    onActivate(row, NSEvent.modifierFlags.contains(.command))
                                }
                        }
                    }
                    if model.sections.isEmpty {
                        Text(model.searchingFiles ? "Searching…" : model.indexingFiles ? "Nothing yet: still reading your files" : "Nothing found")
                            .scaledFont(.system(size: 13))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    }
                }
                .padding(.bottom, 8)
            }
            .onChange(of: model.selection) { _, selected in
                if let selected { proxy.scrollTo(selected) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            switch model.selectedRow?.kind {
            case .calculation: hint("↵", "Copy the Result")
            case .app: hint("↵", "Open"); hint("⌘↵", "Show in Finder")
            case .file: hint("↵", "Open"); hint("⌘↵", "Show in Finder")
            case .window: hint("↵", "Arrange the Front Window")
            case nil: EmptyView()
            }
            Spacer()
            if model.indexingFiles {
                Text("Reading your files…").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            hint("↑↓", "Select")
            hint("esc", "Close")
        }
        .padding(.horizontal, 18)
        .frame(height: 32)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .scaledFont(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.10)))
            Text(label).scaledFont(.system(size: 11))
        }
        .foregroundStyle(AppShellTokens.secondaryInk)
    }
}

private struct LauncherRowView: View {
    let row: LauncherRow
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 28, height: 28)
            if case .calculation = row.kind {
                Text(row.title)
                    .scaledFont(.system(size: 22, weight: .semibold))
                    .lineLimit(1)
                Text("= " + row.subtitle)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
            } else {
                Text(row.title)
                    .scaledFont(.system(size: 14))
                    .lineLimit(1)
                Text(row.subtitle)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(row.trailing)
                .scaledFont(.system(size: 11.5))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: rowHeight)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Color.primary.opacity(0.12) : Color.clear))
        .padding(.horizontal, 8)
    }

    private var rowHeight: CGFloat {
        if case .calculation = row.kind { return 52 }
        return 40
    }

    @ViewBuilder private var icon: some View {
        switch row.kind {
        case .app(let path), .file(let path, _):
            Image(nsImage: LauncherIcons.icon(path)).resizable().interpolation(.high)
        case .window(let command):
            symbol(command.icon)
        case .calculation:
            symbol("equal")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .scaledFont(.system(size: 14, weight: .medium))
            .frame(width: 28, height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.opacity(0.22)))
    }
}

/// The launcher's text field, in AppKit so it takes the keyboard the
/// moment the panel shows (`@FocusState` doesn't in a panel that never
/// activates the app).
struct LauncherField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusTick: Int
    @Environment(\.textScale) private var textScale

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        field.stringValue = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        apply(field)
        field.focusTick = focusTick
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        apply(field)
        if field.focusTick != focusTick {
            field.focusTick = focusTick
            field.focus()
        }
    }

    private func apply(_ field: Field) {
        let size = 21 * textScale
        if field.font?.pointSize != size { field.font = .systemFont(ofSize: size) }
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: NSFont.systemFont(ofSize: size),
            .foregroundColor: NSColor.placeholderTextColor,
        ])
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if text.wrappedValue != field.stringValue { text.wrappedValue = field.stringValue }
        }
    }

    final class Field: NSTextField {
        var focusTick = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.focus() }
        }

        func focus() {
            guard let window else { return }
            if currentEditor() == nil || window.firstResponder !== currentEditor() { window.makeFirstResponder(self) }
        }
    }
}
