import AppKit
import Combine
import OrchestratorProjectDocs
import SwiftUI

/// An artifact in a window of its own (Open in Window): the same page and data as the panel,
/// with room. One window per artifact; asking again brings it forward.
@MainActor
enum ArtifactWindows {
    private static var windows: [String: NSWindow] = [:]
    private static var closers: [String: NSObjectProtocol] = [:]

    /// - `revision`: the project's docs revision now (the window re-reads it as the docs change).
    static func open(projectID: UUID, slug: String, docs: URL, roots: DocsPageRoots, revision: @escaping @MainActor () -> Int) {
        let key = "\(projectID.uuidString)/\(slug)"
        if let window = windows[key] {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let title = ArtifactCatalog(docs: docs).summary(of: slug)?.title ?? slug
        let model = ArtifactWindowModel(revision: revision)
        let content = ArtifactWindowContent(projectID: projectID, slug: slug, docs: docs, roots: roots, model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: content)
        window.setFrameAutosaveName("artifact.\(key)")
        if !window.setFrameUsingName("artifact.\(key)") { window.center() }
        windows[key] = window
        closers[key] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                windows[key] = nil
                if let closer = closers.removeValue(forKey: key) { NotificationCenter.default.removeObserver(closer) }
            }
        }
        window.makeKeyAndOrderFront(nil)
    }
}

/// The docs revision for a window outside the view tree: read again whenever the store says it moved.
@MainActor
final class ArtifactWindowModel: ObservableObject {
    @Published var revision: Int
    private var cancellable: AnyCancellable?

    init(revision: @escaping @MainActor () -> Int) {
        self.revision = revision()
        cancellable = ProjectDocsWiring.store.$revisions.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated {
                let fresh = revision()
                if self?.revision != fresh { self?.revision = fresh }
            }
        }
    }
}

private struct ArtifactWindowContent: View {
    let projectID: UUID
    let slug: String
    let docs: URL
    let roots: DocsPageRoots
    @ObservedObject var model: ArtifactWindowModel

    var body: some View {
        ArtifactPage(projectID: projectID, slug: slug, docs: docs, roots: roots, revision: model.revision)
            .frame(minWidth: 480, minHeight: 320)
    }
}
