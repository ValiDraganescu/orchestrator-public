import AppKit

/// What the editor needs from its host to navigate code: the checkout's
/// root and file list (the caller's index, e.g. Search Everywhere's
/// `FileIndex`), and how to open a place (reveal it in the tree and jump
/// the editor there). One per checkout; the file list is cached briefly
/// and refreshed off the main actor.
///
/// It also keeps the checkout's navigation history, like JetBrains' Back /
/// Forward: every jump records where the caret was, ⌘[ goes back to it,
/// ⌘] forward again.
@MainActor
public final class CodeNavigationContext {
    public let root: String
    private let listFiles: @Sendable () -> [String]
    private let openHandler: (EditorJump) -> Void

    private var cached: [String]?
    private var cachedAt = Date.distantPast
    private static let freshFor: TimeInterval = 30

    /// `listFiles` runs off the main actor and returns paths relative to `root`.
    public init(root: String, listFiles: @escaping @Sendable () -> [String], open: @escaping (EditorJump) -> Void) {
        self.root = root
        self.listFiles = listFiles
        self.openHandler = open
    }

    func files() async -> [String] {
        if let cached, Date().timeIntervalSince(cachedAt) < Self.freshFor { return cached }
        let list = listFiles
        // A stale list answers now; the new one is for the next click.
        if let cached {
            cachedAt = Date()
            Task { [weak self] in
                let fresh = await Task.detached(priority: .utility) { list() }.value
                self?.cached = fresh
            }
            return cached
        }
        let fresh = await Task.detached(priority: .userInitiated) { list() }.value
        cached = fresh
        cachedAt = Date()
        return fresh
    }

    /// Opens `path` in the viewer (a link clicked in rendered Markdown).
    public func openFile(_ path: String) {
        open(path)
    }

    func open(_ path: String, line: Int? = nil, utf16Column: Int = 0, utf16Length: Int = 0) {
        openHandler(EditorJump(path: path, line: line, utf16Column: utf16Column, utf16Length: utf16Length))
    }

    // MARK: History

    /// A caret position: the file and its 1-based line and UTF-16 column.
    public struct Location: Equatable, Sendable {
        public let path: String
        public let line: Int
        public let utf16Column: Int
    }

    private(set) var backStack: [Location] = []
    private(set) var forwardStack: [Location] = []
    private static let historyLimit = 100

    /// A jump is leaving `from`: Back returns there; Forward starts over.
    func recordJump(from: Location?) {
        guard let from else { return }
        if backStack.last != from { backStack.append(from) }
        if backStack.count > Self.historyLimit { backStack.removeFirst(backStack.count - Self.historyLimit) }
        forwardStack.removeAll()
    }

    /// ⌘[: back to where the last jump left from; `current` becomes Forward.
    func goBack(from current: Location?) {
        guard var target = backStack.popLast() else { return NSSound.beep() }
        // Already there (a jump that didn't move): one further back.
        if target == current, let earlier = backStack.popLast() { target = earlier }
        if let current, current != target { forwardStack.append(current) }
        show(target)
    }

    /// ⌘]: undo a Back.
    func goForward(from current: Location?) {
        guard let target = forwardStack.popLast() else { return NSSound.beep() }
        if let current { backStack.append(current) }
        show(target)
    }

    private func show(_ location: Location) {
        open(location.path, line: location.line, utf16Column: location.utf16Column)
    }
}
