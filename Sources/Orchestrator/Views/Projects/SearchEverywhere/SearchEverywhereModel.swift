import Foundation
import OrchestratorCore

/// One checkout's Search Everywhere: the query, its results as flat rows
/// and the keyboard selection. Owned by `ProjectWorkspaceUI` (one per
/// checkout), so reopening the popup brings back the last query.
///
/// Names are matched first and shown at once; text is searched after a
/// short pause and streams in chunk by chunk. Every keystroke cancels the
/// previous search. All the work runs off the main actor.
@MainActor
final class SearchEverywhereModel: ObservableObject {
    enum Scope: String, CaseIterable, Identifiable {
        case all = "All", files = "Files", text = "Text"
        var id: String { rawValue }
    }

    struct Status: Equatable {
        var searching = false
        var nameCount = 0
        var lineCount = 0
        var textFileCount = 0
        var milliseconds: Int?
        var indexedFiles = 0
        var indexTruncated = false
    }

    let checkout: String
    @Published var query = "" {
        didSet { if query != oldValue { search() } }
    }
    @Published var scope: Scope = .all {
        didSet { if scope != oldValue { rebuild() } }
    }
    @Published var includeIgnored = false {
        didSet { if includeIgnored != oldValue { reindex() } }
    }
    /// File types (`FileIndex.type(of:)`) the results are narrowed to;
    /// empty = every type. Kept across queries.
    @Published var types: Set<String> = [] {
        didSet { if types != oldValue { search() } }
    }
    /// The checkout's types with their file counts, for the filter menu.
    @Published private(set) var typeCounts: [TypeCount] = []

    struct TypeCount: Identifiable, Equatable {
        let type: String
        let count: Int
        var id: String { type }
        var label: String { type.isEmpty ? "No extension" : "." + type }
    }
    @Published private(set) var rows: [SearchRow] = []
    @Published var selection: SearchRow.ID?
    @Published private(set) var status = Status()
    /// Bumped whenever the query text should be selected (reopening).
    @Published private(set) var selectQueryTick = 0

    /// Absolute paths, most recent first: the tree's open-file history.
    var recentFiles: () -> [String] = { [] }

    private var index: FileIndex?
    private var names: [NameResult] = []
    private var namesTotal = 0
    private var textFiles: [ContentFileHits] = []
    /// Files whose hits are shown the other way from their section's
    /// default (name matches start folded, text matches open).
    private var toggled: Set<String> = []
    /// Files showing every hit, not just the first few.
    private var showingAll: Set<String> = []
    private var recentQueries: [String] = []
    private var token = CancelToken()
    private var indexing = false

    static let hitsShown = 3

    init(checkout: String) {
        self.checkout = checkout
    }

    // MARK: Lifecycle

    /// The popup opened: re-list the files (the old list serves meanwhile)
    /// and rerun the query against the fresh list.
    func opened() {
        selectQueryTick &+= 1
        reindex()
        if index != nil { search() } else { rebuild() }
    }

    func closed() {
        token.cancel()
        status.searching = false
    }

    private func reindex() {
        guard !indexing else { return }
        indexing = true
        let root = checkout, ignored = includeIgnored
        Task.detached(priority: .userInitiated) { [weak self] in
            let index = FileIndex.load(root: root, includeIgnored: ignored)
            await self?.indexed(index)
        }
    }

    private func indexed(_ fresh: FileIndex) {
        indexing = false
        if fresh.includesIgnored != includeIgnored { reindex(); return }
        let changed = fresh != index
        index = fresh
        status.indexedFiles = fresh.paths.count
        status.indexTruncated = fresh.truncated
        typeCounts = fresh.typeCounts.map { TypeCount(type: $0.type, count: $0.count) }
        if changed { search() } else { rebuild() }
    }

    // MARK: Searching

    private func search() {
        token.cancel()
        let token = CancelToken()
        self.token = token
        toggled = []
        showingAll = []
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let index = index?.filtered(types: types) else {
            names = []
            namesTotal = 0
            textFiles = []
            status.searching = false
            status.milliseconds = nil
            rebuild()
            return
        }
        status.searching = true
        let started = Date()
        let recent = recentFiles().compactMap(relative)
        let pattern = ContentPattern(query)
        Task.detached(priority: .userInitiated) { [weak self] in
            let found = FileSearch.names(query, in: index, recent: recent)
            await self?.namesFound(found.results, total: found.total, token: token)
            guard let pattern else {
                await self?.finished(token: token, started: started)
                return
            }
            // A pause so fast typing doesn't scan every prefix.
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !token.isCancelled else { return }
            FileSearch.content(pattern, in: index, isCancelled: { token.isCancelled }) { hits in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.textFound(hits, token: token) }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finished(token: token, started: started) }
            }
        }
    }

    private func namesFound(_ results: [NameResult], total: Int, token: CancelToken) {
        guard token === self.token else { return }
        names = results
        namesTotal = total
        textFiles = []
        rebuild()
    }

    private func textFound(_ hits: [ContentFileHits], token: CancelToken) {
        guard token === self.token else { return }
        textFiles += hits
        // Most hits first; ties keep the index's path order.
        textFiles = textFiles.enumerated().sorted { a, b in
            a.element.hits.count != b.element.hits.count ? a.element.hits.count > b.element.hits.count : a.offset < b.offset
        }.map(\.element)
        rebuild()
    }

    private func finished(token: CancelToken, started: Date) {
        guard token === self.token else { return }
        status.searching = false
        status.milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        rebuild()
    }

    // MARK: Rows

    private func rebuild() {
        var out: [SearchRow] = []
        let query = query.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            buildRecent(into: &out)
        } else {
            buildResults(into: &out)
        }
        rows = out
        status.nameCount = namesTotal
        status.lineCount = textFiles.reduce(0) { $0 + $1.hits.count }
        status.textFileCount = textFiles.count
        if selection == nil || !out.contains(where: { $0.id == selection && $0.isSelectable }) {
            selection = out.first(where: \.isSelectable)?.id
        }
    }

    private func buildRecent(into out: inout [SearchRow]) {
        let files = recentFiles().compactMap(relative)
            .filter { types.isEmpty || types.contains(FileIndex.type(of: $0)) }
            .prefix(12)
        if !files.isEmpty {
            out.append(.section("Recent files", detail: ""))
            for path in files {
                out.append(SearchRow(id: "r:" + path, kind: .file(FileRowInfo(path: path))))
            }
        }
        if !recentQueries.isEmpty {
            out.append(.section("Recent searches", detail: ""))
            for q in recentQueries {
                out.append(SearchRow(id: "q:" + q, kind: .recentQuery(q)))
            }
        }
    }

    private func buildResults(into out: inout [SearchRow]) {
        let hitsByPath = Dictionary(textFiles.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var named: Set<String> = []
        if scope != .text, !names.isEmpty {
            out.append(.section("Name matches", detail: "\(namesTotal)"))
            for result in names {
                named.insert(result.path)
                appendFile(result.path, nameMatch: result, hits: hitsByPath[result.path], openByDefault: false, into: &out)
            }
            if namesTotal > names.count {
                out.append(SearchRow(id: "n:more", kind: .note("\(namesTotal - names.count) more names: keep typing to narrow")))
            }
        }
        if scope != .files {
            let files = scope == .all ? textFiles.filter { !named.contains($0.path) } : textFiles
            if !files.isEmpty {
                out.append(.section("Text matches", detail: files.count == 1 ? "1 file" : "\(files.count) files"))
                for file in files {
                    appendFile(file.path, nameMatch: nil, hits: file, openByDefault: true, into: &out)
                }
            }
        }
    }

    private func appendFile(_ path: String, nameMatch: NameResult?, hits: ContentFileHits?, openByDefault: Bool, into out: inout [SearchRow]) {
        let isOpen = hits != nil && openByDefault != toggled.contains(path)
        var info = FileRowInfo(path: path)
        info.nameRanges = nameMatch?.nameRanges ?? []
        info.folderRanges = nameMatch?.folderRanges ?? []
        info.hitCount = hits.map { $0.truncated ? "\($0.hits.count)+" : "\($0.hits.count)" }
        info.expanded = hits == nil ? nil : isOpen
        out.append(SearchRow(id: "f:" + path, kind: .file(info)))
        guard isOpen, let hits else { return }
        let shown = showingAll.contains(path) ? hits.hits : Array(hits.hits.prefix(Self.hitsShown))
        for hit in shown {
            out.append(SearchRow(id: "l:\(path):\(hit.line)", kind: .line(path: path, hit: hit)))
        }
        let rest = hits.hits.count - shown.count
        if rest > 0 {
            out.append(SearchRow(id: "m:" + path, kind: .more(path: path, count: rest, truncated: hits.truncated)))
        }
    }

    private func relative(_ absolute: String) -> String? {
        absolute.hasPrefix(checkout + "/") ? String(absolute.dropFirst(checkout.count + 1)) : nil
    }

    // MARK: Interaction

    var selectedRow: SearchRow? { rows.first { $0.id == selection } }

    func move(_ delta: Int) {
        let selectable = rows.filter(\.isSelectable).map(\.id)
        guard !selectable.isEmpty else { return }
        guard let current = selection, let at = selectable.firstIndex(of: current) else {
            selection = selectable.first
            return
        }
        selection = selectable[min(max(at + delta, 0), selectable.count - 1)]
    }

    func cycleScope() {
        let all = Scope.allCases
        scope = all[(all.firstIndex(of: scope)! + 1) % all.count]
    }

    func toggleExpanded(_ path: String) {
        if toggled.contains(path) { toggled.remove(path) } else { toggled.insert(path) }
        rebuild()
    }

    /// What activating `row` does: open a file or line (returned to the
    /// caller), or act inside the popup.
    enum Activation {
        case open(path: String, hit: ContentHit?)
        case handled
    }

    func activate(_ row: SearchRow) -> Activation {
        switch row.kind {
        case .file(let info):
            remember()
            return .open(path: checkout + "/" + info.path, hit: nil)
        case .line(let path, let hit):
            remember()
            return .open(path: checkout + "/" + path, hit: hit)
        case .more(let path, _, _):
            showingAll.insert(path)
            rebuild()
            return .handled
        case .recentQuery(let q):
            query = q
            return .handled
        case .section, .note:
            return .handled
        }
    }

    private func remember() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        recentQueries.removeAll { $0 == q }
        recentQueries.insert(q, at: 0)
        if recentQueries.count > 5 { recentQueries.removeLast() }
    }
}

/// One line of the results list.
struct SearchRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case section(title: String, detail: String)
        case file(FileRowInfo)
        case line(path: String, hit: ContentHit)
        case more(path: String, count: Int, truncated: Bool)
        case recentQuery(String)
        case note(String)
    }

    let id: String
    let kind: Kind

    static func section(_ title: String, detail: String) -> SearchRow {
        SearchRow(id: "s:" + title, kind: .section(title: title, detail: detail))
    }

    var isSelectable: Bool {
        switch kind {
        case .section, .note: return false
        default: return true
        }
    }
}

struct FileRowInfo: Equatable {
    /// Relative to the checkout.
    var path: String
    var nameRanges: [Range<Int>] = []
    var folderRanges: [Range<Int>] = []
    /// Text hits, when the query found any in this file.
    var hitCount: String?
    /// nil = no hits to fold.
    var expanded: Bool?

    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

/// Shared between the main actor and the search task: set once, read
/// from any thread.
private final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
