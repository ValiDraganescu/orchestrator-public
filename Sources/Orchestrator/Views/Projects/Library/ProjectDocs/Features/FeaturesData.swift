import Foundation
import OrchestratorProjectDocs

/// One feature as the list shows it: the folder, who claimed it, and its comments.
struct FeatureRow: Identifiable, Equatable, Sendable {
    let feature: Feature
    /// The agent session that claimed the feature (`docs_feature_claim`).
    let owner: UUID?
    /// Open comments whose last word is the operator's: an agent owes an answer.
    let waiting: Int
    /// Open comments.
    let open: Int

    var id: String { feature.id }
}

/// How far a feature's `tasks.md` is: rows whose State (or Status) cell starts with "Done", of all rows.
struct TaskSummary: Equatable, Sendable {
    let done: Int
    let total: Int

    /// Counts the rows of every table that has a State or Status column; nil when no table has one.
    static func parse(_ markdown: String) -> TaskSummary? {
        var done = 0, total = 0
        var column: Int?
        var inFence = false
        var previous: [String]?
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                column = nil
                previous = nil
                continue
            }
            guard !inFence, trimmed.hasPrefix("|") else {
                column = nil
                previous = nil
                continue
            }
            let cells = Self.cells(trimmed)
            if cells.allSatisfy({ cell in !cell.isEmpty && cell.allSatisfy { $0 == "-" || $0 == ":" } }) {
                // The separator: the row above it is the header.
                column = previous?.firstIndex { ["state", "status"].contains($0.lowercased().replacingOccurrences(of: "*", with: "")) }
            } else if let column, cells.indices.contains(column) {
                total += 1
                let state = cells[column].lowercased().replacingOccurrences(of: "*", with: "")
                if state.hasPrefix("done") || state.hasPrefix("✅") { done += 1 }
            }
            previous = cells
        }
        return total > 0 ? TaskSummary(done: done, total: total) : nil
    }

    // "| a | b \| c |" → ["a", "b | c"].
    private static func cells(_ row: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in row.dropFirst() {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { cells.append(rest) }
        return cells
    }
}

/// What the picked feature's page needs, read in one go.
struct FeatureDetail: Equatable, Sendable {
    let id: String
    let tabs: [FeatureTab]
    /// The threads of `resolved-issues.md`: the open ones first, each group in file order.
    let threads: [IssueThread]
    /// Oldest first.
    let comments: [DocComment]
    let tasks: TaskSummary?
}

/// The file reads behind the Features page. Never called on the main thread.
enum FeaturesLoader {
    static func rows(docs: URL, project: UUID, owners: FeatureOwners) -> [FeatureRow] {
        let claimed = owners.all(project: project)
        let comments = CommentStore(docs: docs)
        return FeatureCatalog(docs: docs).list().map { feature in
            let open = ((try? comments.list(feature: feature.id, openOnly: true)) ?? [])
            return FeatureRow(feature: feature, owner: claimed[feature.id], waiting: open.filter(\.isWaitingForAgent).count, open: open.count)
        }
    }

    static func detail(docs: URL, feature id: String) -> FeatureDetail {
        let catalog = FeatureCatalog(docs: docs)
        let threads = (try? catalog.threads(of: id)) ?? []
        let tasks = (try? catalog.existingFolder(of: id)).flatMap { folder in
            (try? String(contentsOf: folder.appendingPathComponent("tasks.md"), encoding: .utf8)).flatMap(TaskSummary.parse)
        }
        return FeatureDetail(
            id: id,
            tabs: (try? catalog.tabs(of: id)) ?? [],
            threads: threads.filter { !$0.isResolved } + threads.filter(\.isResolved),
            comments: (try? CommentStore(docs: docs).list(feature: id)) ?? [],
            tasks: tasks
        )
    }

    /// "Private mode (v2)" → `private-mode-v2`: the folder a new feature's name gives.
    static func featureID(fromName name: String) -> String {
        var id = ""
        for scalar in name.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                id.unicodeScalars.append(scalar)
            } else if !id.isEmpty, !id.hasSuffix("-") {
                id.append("-")
            }
        }
        while id.hasSuffix("-") { id.removeLast() }
        return id
    }
}
