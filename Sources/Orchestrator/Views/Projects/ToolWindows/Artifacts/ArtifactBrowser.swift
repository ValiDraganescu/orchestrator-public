import AppKit
import OrchestratorProjectDocs
import WebKit

/// What the browser bar of one artifact view shows and does: back, forward, reload, the address
/// (the path inside the artifact, `/reports/q3.html#top`) and the address bar's suggestions. The
/// history is the web view's own (`WKBackForwardList`), so a page's links, an app's own routes
/// (`pushState`, `#/orders`) and typed addresses all go back and forward as in a browser.
@MainActor
final class ArtifactBrowser: ObservableObject {
    let projectID: UUID
    let slug: String

    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    /// The open page's address; `/` is `index.html`.
    @Published private(set) var address = "/"
    /// The artifact's pages (`ArtifactPages.list`), read off main when its files change.
    @Published var pages: [ArtifactPageEntry] = []
    /// The address bar's text while it is being edited; nil when it shows `address`.
    @Published var editingText: String?
    /// The highlighted suggestion; -1 is none (Return goes to the typed text).
    @Published var highlighted = -1

    private(set) weak var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []

    init(projectID: UUID, slug: String) {
        self.projectID = projectID
        self.slug = slug
        if let url = ArtifactViewMemory.url(projectID: projectID, slug: slug), let address = ArtifactURL.address(of: url) {
            self.address = address
        }
    }

    func attach(_ webView: WKWebView) {
        self.webView = webView
        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.set(\.canGoBack, view.canGoBack) }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.set(\.canGoForward, view.canGoForward) }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.set(\.isLoading, view.isLoading) }
            },
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.urlChanged(view.url, title: view.title) }
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.urlChanged(view.url, title: view.title) }
            },
        ]
    }

    func detach() {
        observations = []
    }

    private func set<Value: Equatable>(_ key: ReferenceWritableKeyPath<ArtifactBrowser, Value>, _ value: Value) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    /// A page of the artifact is open (a link, a route, back, a reload): remembered for the next
    /// view of this artifact and for the address bar's history.
    private func urlChanged(_ url: URL?, title: String?) {
        guard let url, ArtifactURL.parse(url)?.slug == slug, let address = ArtifactURL.address(of: url) else { return }
        set(\.address, address)
        ArtifactViewMemory.visited(url: url, address: address, title: title ?? "", projectID: projectID, slug: slug)
    }

    // MARK: - Actions

    func back() { webView?.goBack() }
    func forward() { webView?.goForward() }

    func reloadOrStop() {
        guard let webView else { return }
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }

    /// Opens what the address bar holds: a suggestion, else the typed address. False when the
    /// address leaves the artifact.
    @discardableResult
    func commit() -> Bool {
        let list = suggestions
        let target: String
        if list.indices.contains(highlighted) {
            target = list[highlighted].address
        } else {
            target = editingText ?? address
        }
        guard go(target) else {
            NSSound.beep()
            return false
        }
        endEditing()
        return true
    }

    @discardableResult
    func go(_ text: String) -> Bool {
        guard let webView, let url = ArtifactURL.url(projectID: projectID, slug: slug, address: text, current: webView.url) else { return false }
        webView.load(URLRequest(url: url))
        return true
    }

    func beginEditing(_ text: String) {
        if editingText == nil { editingText = text }
        highlighted = -1
    }

    func typed(_ text: String) {
        editingText = text
        highlighted = suggestions.isEmpty || text.trimmingCharacters(in: .whitespaces).isEmpty ? -1 : 0
    }

    func move(_ step: Int) {
        let count = suggestions.count
        guard count > 0 else { return }
        highlighted = min(max(highlighted + step, -1), count - 1)
    }

    func endEditing() {
        editingText = nil
        highlighted = -1
    }

    // MARK: - Suggestions

    /// The pages that match the typed text: the artifact's pages, then the pages visited in this
    /// run that are not among them. Everything when the text is the address as it was (the bar
    /// was just clicked): a list of where one can go.
    var suggestions: [ArtifactPageEntry] {
        guard let text = editingText else { return [] }
        let visited = ArtifactViewMemory.history(projectID: projectID, slug: slug)
        let known = Set(pages.map(\.address))
        let all = pages + visited.filter { !known.contains($0.address) }
        let query = text == address ? "" : text
        return Array(ArtifactPages.matching(query, in: all).prefix(50))
    }

    /// Whether a suggestion came from the history rather than the artifact's files.
    func isVisited(_ entry: ArtifactPageEntry) -> Bool {
        !pages.contains(where: { $0.address == entry.address })
    }
}

/// Each artifact's view state for the run, by artifact: its zoom, the page that was open and the
/// pages visited. A new view of the same artifact (the panel again after another place, Open in
/// Window, a reload after its files changed) starts on that page at that zoom.
@MainActor
enum ArtifactViewMemory {
    private struct Entry {
        var zoom: CGFloat?
        var url: URL?
        var visited: [ArtifactPageEntry] = []
    }

    private static var entries: [String: Entry] = [:]
    private static let historyLimit = 50

    static func zoom(projectID: UUID, slug: String) -> CGFloat? { entries[key(projectID, slug)]?.zoom }

    static func save(zoom: CGFloat, projectID: UUID, slug: String) {
        entries[key(projectID, slug), default: Entry()].zoom = abs(zoom - 1) < 0.01 ? nil : zoom
    }

    static func url(projectID: UUID, slug: String) -> URL? { entries[key(projectID, slug)]?.url }

    /// Newest first.
    static func history(projectID: UUID, slug: String) -> [ArtifactPageEntry] { entries[key(projectID, slug)]?.visited ?? [] }

    static func visited(url: URL, address: String, title: String, projectID: UUID, slug: String) {
        var entry = entries[key(projectID, slug)] ?? Entry()
        entry.url = url
        let previous = entry.visited.first(where: { $0.address == address })
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.visited.removeAll { $0.address == address }
        entry.visited.insert(ArtifactPageEntry(address: address, title: name.isEmpty ? previous?.title ?? address : name), at: 0)
        if entry.visited.count > historyLimit { entry.visited.removeLast(entry.visited.count - historyLimit) }
        entries[key(projectID, slug)] = entry
    }

    private static func key(_ projectID: UUID, _ slug: String) -> String { projectID.uuidString + "/" + slug }
}
