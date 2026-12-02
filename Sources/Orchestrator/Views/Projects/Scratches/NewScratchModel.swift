import Foundation
import OrchestratorCore

/// New Scratch File's popup state: the filter, the rows it leaves and the
/// selected one. Languages first (pick one to make a scratch), then the
/// scratches already made (pick one to open it).
@MainActor
final class NewScratchModel: ObservableObject {
    enum Row: Identifiable, Equatable {
        case language(ScratchLanguage)
        case scratch(ScratchStore.Scratch)

        var id: String {
            switch self {
            case .language(let lang): return "lang:" + lang.ext
            case .scratch(let scratch): return "file:" + scratch.path
            }
        }
    }

    @Published var query = "" {
        didSet { if query != oldValue { rebuild(); selection = rows.first?.id } }
    }
    @Published private(set) var rows: [Row] = []
    @Published var selection: String?
    /// Bumped on every open so the field takes the keyboard again.
    @Published private(set) var selectQueryTick = 0
    @Published var error: String?

    let store: ScratchStore
    private var scratches: [ScratchStore.Scratch] = []
    private var recent: [String] = []

    init(store: ScratchStore = ScratchStore()) {
        self.store = store
    }

    var languageCount: Int { rows.filter { if case .language = $0 { true } else { false } }.count }

    var selectedRow: Row? { rows.first { $0.id == selection } }

    func opened() {
        query = ""
        error = nil
        recent = ScratchRecents.load()
        scratches = store.list()
        rebuild()
        selection = rows.first?.id
        selectQueryTick += 1
    }

    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selection } ?? -1
        selection = rows[max(0, min(rows.count - 1, index + delta))].id
    }

    /// The file to open for `row`: a new scratch for a language, else the
    /// scratch itself. Nil (with `error` set) when it can't be made.
    func activate(_ row: Row) -> String? {
        switch row {
        case .scratch(let scratch):
            return scratch.path
        case .language(let lang):
            do {
                let path = try store.create(ext: lang.ext)
                ScratchRecents.note(lang.ext)
                return path
            } catch {
                self.error = "Couldn't create the scratch: \(error.localizedDescription)"
                return nil
            }
        }
    }

    private func rebuild() {
        let langs = ScratchLanguage.matching(query, recent: recent).map(Row.language)
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let files = scratches
            .filter { q.isEmpty || $0.name.lowercased().contains(q.hasPrefix(".") ? String(q.dropFirst()) : q) }
            .prefix(30)
            .map(Row.scratch)
        rows = langs + files
    }
}
