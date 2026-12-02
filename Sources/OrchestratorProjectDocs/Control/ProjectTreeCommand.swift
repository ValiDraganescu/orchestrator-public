import Foundation
import OrchestratorCore
import OrchestratorShared

/// `docs_project_tree { q?, limit? }`: the project's pages by entry point, each with the
/// features whose docs mention its path. Read from the code on every call (the module runs
/// in `node`, off the main actor).
enum ProjectTreeCommand {
    static let defaultLimit = 100
    static let maxLimit = 500

    static func run(_ args: [String: AnyCodable], _ docs: URL, mainCheckout: URL, loader: ProjectTreeLoader) async throws -> [String: Any] {
        guard let tree = try await loader.load(mainCheckout: mainCheckout, docs: docs) else {
            throw CommandError("docs_project_tree: this project has no Project tree. Its profile (\(docs.appendingPathComponent(DocsProfile.fileName).path)) names no module: add `tree: <path to a .mjs, relative to the main checkout>` to its front matter. The module's default export is `async ({ root, tree }) => [tree(name, host, [{ path, file }…])…]`, one entry per entry point.")
        }
        let query = ProjectDocsControlHandlers.string(args, "q") ?? ""
        let limit = min(max(ProjectDocsControlHandlers.int(args, "limit") ?? defaultLimit, 1), maxLimit)
        let pages = ProjectTreeListing.pages(tree, query: query)
        var out: [String: Any] = [
            "module": tree.module,
            "entry_points": tree.entries.map { entry -> [String: Any] in
                var item: [String: Any] = ["name": entry.name, "pages": entry.pageCount]
                if !entry.host.isEmpty { item["host"] = entry.host }
                return item
            },
            "pages": pages.prefix(limit).map { group, page -> [String: Any] in
                var item: [String: Any] = [
                    "entry": group, "path": page.path,
                    "features": page.features.map { ["id": $0.id, "title": $0.title] },
                ]
                if let file = page.file { item["file"] = file }
                return item
            },
            "total": pages.count,
            "all_pages": tree.pageCount,
        ]
        if pages.count > limit {
            out["truncated"] = true
            out["note"] = "Showing \(limit) of \(pages.count): narrow with q, or raise limit (max \(maxLimit))."
        }
        return out
    }

    /// The error as an agent reads it: what failed, then the module's own words.
    static func message(_ error: ProjectTreeError) -> String {
        let text = error.errorDescription ?? "\(error)"
        let detail = error.detail
        return "\(error.title). \(text)" + (detail.isEmpty ? "" : "\n\(detail)")
    }
}
