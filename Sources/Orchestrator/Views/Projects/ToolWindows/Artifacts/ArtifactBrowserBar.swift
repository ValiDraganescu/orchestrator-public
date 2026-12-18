import AppKit
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The bar over an artifact's page, as in a browser: back, forward, reload (stop while loading)
/// and the address bar. The address is the path inside the artifact (`/`, `/reports/q3.html`,
/// `/#/orders`); typing filters the artifact's pages and the pages visited (`ArtifactSuggestions`,
/// shown over the page), ↑ / ↓ pick one, Return goes, Esc gives the address back.
struct ArtifactBrowserBar: View {
    @ObservedObject var browser: ArtifactBrowser

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppShellTokens.paddingXS) {
                button("chevron.left", "Back", enabled: browser.canGoBack) { browser.back() }
                button("chevron.right", "Forward", enabled: browser.canGoForward) { browser.forward() }
                button(browser.isLoading ? "xmark" : "arrow.clockwise", browser.isLoading ? "Stop" : "Reload the page", enabled: true) {
                    browser.reloadOrStop()
                }
                ArtifactAddressField(browser: browser)
                    .frame(height: 22)
                    .padding(.horizontal, AppShellTokens.paddingS)
                    .background(Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .frame(height: 32)
            Divider()
        }
    }

    private func button(_ symbol: String, _ help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? AppShellTokens.secondaryInk : AppShellTokens.secondaryInk.opacity(0.4))
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The address bar's field, in AppKit so ↑ / ↓ / Return / Esc reach it before the field editor
/// moves the caret (`doCommandBy`), and a click selects the whole address as a browser's does.
struct ArtifactAddressField: NSViewRepresentable {
    @ObservedObject var browser: ArtifactBrowser
    @Environment(\.textScale) private var textScale

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        // `controlTextDidBeginEditing` comes only with the first keystroke: the list opens on focus.
        field.onFocus = { [weak field, coordinator = context.coordinator] in
            guard let field else { return }
            coordinator.browser.beginEditing(field.stringValue)
        }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("Address")
        field.placeholderString = "Go to a page of this artifact"
        apply(field)
        field.stringValue = browser.address
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.browser = browser
        apply(field)
        // While it is being edited the text is the operator's; else it is the open page's address.
        if browser.editingText == nil, field.currentEditor() == nil, field.stringValue != browser.address {
            field.stringValue = browser.address
        }
    }

    /// The width it is offered, never its text's: an NSTextField asks for its placeholder's
    /// width, which made the bar (and the page under it) wider than a narrow panel.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: Field, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 120, height: field.intrinsicContentSize.height)
    }

    private func apply(_ field: Field) {
        let size = 11.5 * textScale
        if field.font?.pointSize != size { field.font = .monospacedSystemFont(ofSize: size, weight: .regular) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var browser: ArtifactBrowser

        init(browser: ArtifactBrowser) {
            self.browser = browser
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            browser.beginEditing(field.stringValue)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            browser.typed(field.stringValue)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            // Later, so a click on a suggestion (which takes the keyboard from the field) still lands.
            let browser = self.browser
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard let field = obj.object as? NSTextField, field.currentEditor() == nil else { return }
                browser.endEditing()
                field.stringValue = browser.address
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)):
                if browser.editingText == nil { browser.beginEditing(control.stringValue) }
                browser.move(1)
            case #selector(NSResponder.moveUp(_:)):
                browser.move(-1)
            case #selector(NSResponder.insertNewline(_:)):
                if browser.editingText == nil { browser.beginEditing(control.stringValue) }
                if browser.commit() { leave(control) }
            case #selector(NSResponder.cancelOperation(_:)):
                if browser.editingText != nil, browser.editingText != browser.address {
                    // First Esc: the address back, the list closed; the second leaves the field.
                    browser.endEditing()
                    control.stringValue = browser.address
                    textView.string = browser.address
                    textView.selectAll(nil)
                    browser.beginEditing(browser.address)
                } else {
                    browser.endEditing()
                    control.stringValue = browser.address
                    leave(control)
                }
            default:
                return false
            }
            return true
        }

        /// The keyboard goes back to the page.
        private func leave(_ control: NSControl) {
            if let webView = browser.webView { control.window?.makeFirstResponder(webView) }
        }
    }

    final class Field: NSTextField {
        var onFocus: (() -> Void)?

        /// A click in the field selects the whole address, as in a browser; a second click places the caret.
        override func mouseDown(with event: NSEvent) {
            let hadFocus = currentEditor() != nil && window?.firstResponder === currentEditor()
            super.mouseDown(with: event)
            if !hadFocus { currentEditor()?.selectAll(nil) }
        }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became {
                DispatchQueue.main.async { [weak self] in
                    self?.currentEditor()?.selectAll(nil)
                    self?.onFocus?()
                }
            }
            return became
        }
    }
}

/// The address bar's list, over the top of the page while the address is being edited: the
/// artifact's pages and the pages visited, filtered by what is typed; a click goes.
struct ArtifactSuggestions: View {
    @ObservedObject var browser: ArtifactBrowser
    @State private var pressed = false

    var body: some View {
        let list = browser.suggestions
        if browser.editingText != nil, !list.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(list.enumerated()), id: \.element.address) { index, entry in
                            row(entry, index: index)
                                .id(index)
                        }
                    }
                    .padding(AppShellTokens.paddingXS)
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: browser.highlighted) { _, index in
                    if index >= 0 { proxy.scrollTo(index) }
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.top, AppShellTokens.paddingXS)
        }
    }

    private func row(_ entry: ArtifactPageEntry, index: Int) -> some View {
        let current = entry.address == browser.address
        return HStack(spacing: AppShellTokens.paddingS) {
            Image(systemName: browser.isVisited(entry) ? "clock" : (current ? "checkmark" : "doc"))
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 16)
            Text(entry.title)
                .scaledFont(.system(size: 12, weight: current ? .semibold : .regular))
                .lineLimit(1)
            Spacer(minLength: AppShellTokens.paddingS)
            Text(entry.address)
                .scaledFont(.system(size: 11).monospaced())
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, AppShellTokens.paddingS)
        .frame(height: 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(index == browser.highlighted ? Color.accentColor.opacity(0.18) : Color.clear,
                    in: RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall, style: .continuous))
        .contentShape(Rectangle())
        .onHover { inside in if inside { browser.highlighted = index } }
        // On the press, not the release: the press takes the keyboard from the field, and the
        // list goes when the field stops editing.
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
            guard !pressed else { return }
            pressed = true
            if browser.go(entry.address) { browser.endEditing() }
            if let webView = browser.webView { webView.window?.makeFirstResponder(webView) }
            DispatchQueue.main.async { pressed = false }
        })
        .help(entry.address)
    }
}
