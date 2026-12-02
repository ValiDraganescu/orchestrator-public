import CoreGraphics
import Foundation
import OrchestratorProjectDocs
import OrchestratorUI

/// The Issues tracker as the page shows it, read in one go off the main actor.
///
/// Equal only to itself (one `load`), so SwiftUI's check of a view's properties never walks
/// every row and thread (see `KnowledgeSnapshot`).
struct IssuesSnapshot: Sendable, Equatable {
    /// `tasks.md`.
    let open: [IssueRow]
    /// `tasks-archive.md`.
    let archive: [IssueRow]
    /// The threads of `resolved-issues.md`, by id (lower case); the first one with an id wins.
    let threads: [String: IssueThread]

    private let identity = UUID()

    static func == (lhs: IssuesSnapshot, rhs: IssuesSnapshot) -> Bool { lhs.identity == rhs.identity }

    init(open: [IssueRow], archive: [IssueRow], threads: [IssueThread]) {
        self.open = open
        self.archive = archive
        var byID: [String: IssueThread] = [:]
        for thread in threads where byID[thread.id] == nil { byID[thread.id] = thread }
        self.threads = byID
    }

    static func load(docs: URL) -> IssuesSnapshot {
        let tracker = IssueTracker(docs: docs)
        let rows = tracker.read()
        return IssuesSnapshot(open: rows.open, archive: rows.archive, threads: tracker.threads())
    }

    func rows(archive: Bool) -> [IssueRow] { archive ? self.archive : open }

    func thread(_ id: String) -> IssueThread? { threads[id.lowercased()] }

    /// The row with this id (any case), and whether it is in the archive.
    func row(_ id: String) -> (row: IssueRow, isArchived: Bool)? {
        let wanted = id.lowercased()
        if let row = open.first(where: { $0.id.lowercased() == wanted }) { return (row, false) }
        if let row = archive.first(where: { $0.id.lowercased() == wanted }) { return (row, true) }
        return nil
    }
}

/// What one view (New or Archive) shows for a filter: the rows in order, the tags to pick from.
struct IssuesListing: Sendable, Equatable {
    struct Tag: Sendable, Equatable, Identifiable {
        /// The whole tag: `severity:major`.
        let tag: String
        /// What the chip says: `major`.
        let value: String
        /// Rows of the view that carry it, the filter aside.
        let count: Int
        let isOn: Bool
        var id: String { tag }
    }

    struct Group: Sendable, Equatable, Identifiable {
        let name: String
        let tags: [Tag]
        var id: String { name }
        /// "flags" for the bare ones.
        var label: String { name == "flag" ? "flags" : name }
    }

    struct SeverityCount: Sendable, Equatable, Identifiable {
        let severity: String
        let count: Int
        var id: String { severity }
    }

    /// The rows that pass the filter, sorted.
    let rows: [IssueRow]
    /// Every row of the view.
    let total: Int
    let groups: [Group]
    /// Rows of the view per severity (`Major`, `Minor`, `Question`, `Note`), the filter aside; zero ones left out.
    let severities: [SeverityCount]
    /// Whether any row of the view has tags (the archive may have none).
    let hasTags: Bool

    static func make(_ all: [IssueRow], tags: [String], query: String, sort: IssueSort) -> IssuesListing {
        let filter = IssueTags.parseFilter(tags.joined(separator: ","))
        let on = Set(filter)
        var groups: [Group] = IssueTags.groups(in: all).map { group in
            Group(name: group.group, tags: group.tags.map { Tag(tag: $0.tag, value: $0.value, count: $0.count, isOn: on.contains($0.tag)) })
        }
        // A tag picked earlier that no row carries any more stays on show, so it can be switched off.
        let known = Set(groups.flatMap { $0.tags.map(\.tag) })
        for tag in filter where !known.contains(tag) {
            let name = IssueTags.group(of: tag)
            let chip = Tag(tag: tag, value: name == "flag" ? tag : String(tag.dropFirst(name.count + 1)), count: 0, isOn: true)
            if let index = groups.firstIndex(where: { $0.name == name }) {
                groups[index] = Group(name: name, tags: groups[index].tags + [chip])
            } else {
                groups.append(Group(name: name, tags: [chip]))
            }
        }
        return IssuesListing(
            rows: sorted(IssueTracker.filter(all, tags: filter, query: query), by: sort),
            total: all.count, groups: groups,
            severities: IssueTracker.severities.compactMap { severity in
                let count = all.filter { $0.severity == severity }.count
                return count > 0 ? SeverityCount(severity: severity, count: count) : nil
            },
            hasTags: all.contains { !$0.tags.isEmpty })
    }

    /// Major first: the position in `IssueTracker.severities`; a row without one comes last.
    static func severityRank(_ severity: String) -> Int {
        IssueTracker.severities.firstIndex(of: severity) ?? IssueTracker.severities.count
    }

    /// The rows in the picked order; rows that tie keep the file's order.
    static func sorted(_ rows: [IssueRow], by sort: IssueSort) -> [IssueRow] {
        let before: (IssueRow, IssueRow) -> Bool
        switch sort {
        case .table: return rows
        case .idAscending: before = { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        case .idDescending: before = { $0.id.localizedStandardCompare($1.id) == .orderedDescending }
        case .severityDescending: before = { severityRank($0.severity) < severityRank($1.severity) }
        case .severityAscending: before = { severityRank($0.severity) > severityRank($1.severity) }
        }
        return rows.enumerated().sorted { a, b in
            if before(a.element, b.element) { return true }
            if before(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// The filter with `tag` switched: added when off, removed when on.
    static func toggling(_ tag: String, in tags: [String]) -> [String] {
        tags.contains(tag) ? tags.filter { $0 != tag } : tags + [tag]
    }
}

/// The table's columns, and which of them fit a width.
enum IssueColumn: Int, CaseIterable, Sendable {
    case id, title, severity, area, state, tags

    var title: String {
        switch self {
        case .id: return "ID"
        case .title: return "Title"
        case .severity: return "Severity"
        case .area: return "Area"
        case .state: return "State"
        case .tags: return "Tags"
        }
    }

    var width: CGFloat {
        switch self {
        case .id: return 176
        case .title: return 220 // its minimum: the title takes what is left
        case .severity: return 76
        case .area: return 150
        case .state: return 80
        case .tags: return 216
        }
    }

    static let gap: CGFloat = 12
    static let inset: CGFloat = 12
    /// The height of every row of the table, at text scale 1: one line of 12pt text and a compact
    /// chip, with 7pt above and below. Fixed so the lazy table never re-places rows as they come in.
    static let rowHeight: CGFloat = 30

    /// The columns that fit `width`, in order. Tags go first, then the area, the state, the id:
    /// the title and the severity always stay. A width not measured yet (0) shows every column.
    static func fitting(_ width: CGFloat, hasTags: Bool) -> [IssueColumn] {
        let all = allCases.filter { hasTags || $0 != .tags }
        let widths = all.map { $0.width + gap }
        let drop = [IssueColumn.tags, .area, .state, .id].compactMap { all.firstIndex(of: $0) }
        return PaneFit.shown(widths, dropOrder: drop, into: width > 0 ? width - 2 * inset + gap : 0).map { all[$0] }
    }
}
