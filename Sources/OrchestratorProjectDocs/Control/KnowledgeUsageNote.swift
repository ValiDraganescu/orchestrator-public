import Foundation

/// Records what a `docs_kb_*` / `docs_check` call did (source `.tool`) and hands the
/// command's result back unchanged; a `docs_kb_show` also goes on the caller terminal's
/// homework read list. Both only enqueue, so a handler never waits for the database or the
/// disk; with neither nothing happens.
struct KnowledgeUsageNote {
    let usage: KnowledgeUsageRecorder?
    var reads: HomeworkReads? = nil
    let project: UUID
    let caller: ProjectDocsControlHandlers.Caller

    private func record(_ kind: KnowledgeUsageEvent.Kind, slug: String? = nil, query: String? = nil,
                        hits: [String] = [], hitCount: Int? = nil) {
        usage?.record(KnowledgeUsageEvent(
            project: project, session: caller.session,
            agent: caller.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            kind: kind, source: .tool, slug: slug, query: query, hits: hits, hitCount: hitCount))
    }

    /// `docs_kb_search`: the words, the slugs returned (best first) and how many.
    func search(_ out: [String: Any], query: String?) -> [String: Any] {
        let hits = (out["hits"] as? [[String: Any]] ?? []).compactMap { $0["slug"] as? String }
        record(.search, query: query, hits: hits, hitCount: hits.count)
        return out
    }

    /// `docs_kb_show`: reached only when the document exists (a missing one throws before).
    func open(_ out: [String: Any]) -> [String: Any] {
        let slug = out["slug"] as? String
        record(.open, slug: slug)
        if let slug, let session = caller.session { reads?.opened(project: project, terminal: session, slug: slug) }
        return out
    }

    /// `docs_kb_new`.
    func write(_ out: [String: Any]) -> [String: Any] {
        record(.write, slug: out["slug"] as? String)
        return out
    }

    /// `docs_check`.
    func check(_ out: [String: Any]) -> [String: Any] {
        record(.check)
        return out
    }
}
