import AppKit
import SwiftUI

/// `FindBarView` bound to a `FindSession`. Shown over a pane with
/// `.findBar(session, pane:)`.
struct FindBar: NSViewRepresentable {
    @ObservedObject var session: FindSession

    final class Coordinator {
        var focusRequest = -1
        var replaceFocusRequest = -1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> FindBarView {
        let bar = FindBarView()
        let session = session
        bar.onQueryChange = { [weak session] in session?.setQuery($0) }
        bar.onReplacementChange = { [weak session] in session?.replacement = $0 }
        bar.onNext = { [weak session] in session?.next() }
        bar.onPrevious = { [weak session] in session?.previous() }
        bar.onReplace = { [weak session] in session?.replaceCurrent() }
        bar.onReplaceAll = { [weak session] in session?.replaceAll() }
        bar.onToggleReplace = { [weak session] in session?.showsReplace.toggle() }
        bar.onClose = { [weak session] in session?.close() }
        return bar
    }

    func updateNSView(_ bar: FindBarView, context: Context) {
        bar.show(query: session.query)
        bar.show(replacement: session.replacement)
        bar.show(canReplace: session.canReplace, replaceOpen: session.showsReplace)
        bar.show(status: session.status, queryEmpty: session.query.isEmpty)
        let coordinator = context.coordinator
        if coordinator.focusRequest != session.focusRequest {
            coordinator.focusRequest = session.focusRequest
            // Once the bar is in the window.
            DispatchQueue.main.async { bar.focusQuery() }
        }
        if coordinator.replaceFocusRequest != session.replaceFocusRequest {
            coordinator.replaceFocusRequest = session.replaceFocusRequest
            DispatchQueue.main.async { bar.focusReplacement() }
        }
    }
}

extension View {
    /// The find bar floats at the top-right of this pane while `session`
    /// shows it here (VS Code's place for it).
    public func findBar(_ session: FindSession?, pane: FindSession.Pane) -> some View {
        modifier(FindBarOverlay(session: session, pane: pane))
    }
}

private struct FindBarOverlay: ViewModifier {
    let session: FindSession?
    let pane: FindSession.Pane

    func body(content: Content) -> some View {
        if let session {
            content.overlay(alignment: .topTrailing) { Shown(session: session, pane: pane) }
        } else {
            content
        }
    }

    private struct Shown: View {
        @ObservedObject var session: FindSession
        let pane: FindSession.Pane

        var body: some View {
            if session.isOpen, session.pane == pane {
                FindBar(session: session)
                    .frame(maxWidth: 430)
                    .frame(height: FindBarView.height(replaceOpen: session.showsReplace && session.canReplace))
                    .padding(.top, 6)
                    .padding(.trailing, 18)
            }
        }
    }
}
