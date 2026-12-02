import AppKit
import OrchestratorUI
import SwiftUI

/// The find keys for a viewer: ⌘F find, ⌥⌘F find and replace, ⌘G / ⇧⌘G
/// next / previous, ⌘E use the selection, Esc closes the bar. A zero-size
/// view in the viewer's background: a window offers every key equivalent
/// to its whole view tree before the menu, so this sees them wherever the
/// focus is.
///
/// - Focus inside a pane (`FindPaneView`: the editor, the table, the
///   tree, the page, the PDF): that pane.
/// - Focus in the find bar: the bar handles its own keys.
/// - Focus in a terminal or any other text input: not ours (the terminal
///   has its own ⌘F).
/// - Anywhere else (the file tree, nothing): `defaultPane`, the pane on
///   screen the user last searched, else the viewer's main one.
///
/// Nothing on a screen the window keeps mounted but hidden
/// (`screenIsShown`).
public struct FindKeyCatcher: NSViewRepresentable {
    let session: FindSession
    let defaultPane: () -> FindSession.Pane?

    public init(session: FindSession, defaultPane: @escaping () -> FindSession.Pane?) {
        self.session = session
        self.defaultPane = defaultPane
    }

    public func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        updateNSView(view, context: context)
        return view
    }

    public func updateNSView(_ view: CatcherView, context: Context) {
        view.session = session
        view.defaultPane = defaultPane
        view.isShown = context.environment.screenIsShown
    }

    public final class CatcherView: NSView {
        weak var session: FindSession?
        var defaultPane: (() -> FindSession.Pane?)?
        var isShown = true

        override public var acceptsFirstResponder: Bool { false }

        override public func hitTest(_ point: NSPoint) -> NSView? { nil }

        override public func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard isShown, event.type == .keyDown, let window, event.window === window, window.isKeyWindow,
                  let target = target(in: window) else { return false }
            let (session, pane) = target
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key = event.charactersIgnoringModifiers?.lowercased()
            if event.keyCode == 53, flags.isEmpty {
                // Esc in the content closes the bar; otherwise it isn't ours.
                guard session.isOpen, session.pane == pane else { return false }
                session.close()
                return true
            }
            switch (key, flags) {
            case ("f", [.command]): session.open(pane)
            case ("f", [.command, .option]): session.open(pane, replace: true)
            case ("g", [.command]): session.step(forward: true, in: pane)
            case ("g", [.command, .shift]): session.step(forward: false, in: pane)
            case ("e", [.command]): session.useSelection(in: pane)
            default: return false
            }
            return true
        }

        /// The session and pane the focus puts these keys in, if any.
        private func target(in window: NSWindow) -> (FindSession, FindSession.Pane)? {
            let responder = window.firstResponder
            // The field editor stands in for the field it edits.
            let focused: NSView? = {
                if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate as? NSView ?? editor }
                return responder as? NSView
            }()
            if let focused {
                if let pane = focused.enclosingFindPane, let session = pane.findSession { return (session, pane.findPane) }
                if Self.isInside(FindBarView.self, focused) { return nil }
                // A terminal, a filter field, a note: they keep ⌘F / Esc.
                if focused is NSText || focused is NSTextField || Self.acceptsText(focused) { return nil }
            }
            guard let session, let pane = defaultPane?() else { return nil }
            return (session, pane)
        }

        private static func isInside<T: NSView>(_ type: T.Type, _ view: NSView) -> Bool {
            var current: NSView? = view
            while let v = current {
                if v is T { return true }
                current = v.superview
            }
            return false
        }

        /// A view that takes typing (a terminal: `NSTextInputClient`). Not
        /// a SwiftUI hosting view, which is one too but stands for whatever
        /// SwiftUI control has the focus (a list row).
        private static func acceptsText(_ view: NSView) -> Bool {
            view is NSTextInputClient && !view.className.contains("Hosting")
        }
    }
}
