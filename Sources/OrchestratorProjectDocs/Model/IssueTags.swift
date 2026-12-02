import Foundation

/// One tag in use, with how many rows carry it.
public struct IssueTagCount: Sendable, Equatable, Identifiable {
    /// The whole tag: `severity:major`, or a flag like `needs-clarification`.
    public let tag: String
    /// The part after the group: `major`; a flag's value is the flag itself.
    public let value: String
    public let count: Int
    public var id: String { tag }
}

/// The tags of one group, most used first.
public struct IssueTagGroup: Sendable, Equatable, Identifiable {
    /// `severity`, `effort`, `flag`, `system`, `type`, `topic`, or a group of the project's own.
    public let group: String
    public let tags: [IssueTagCount]
    public var id: String { group }
}

/// Tags on the Issues tracker's rows, and the filter rule.
///
/// A tag is `group:value` (`severity:major`, `effort:easy`) or a bare flag
/// (`needs-clarification`). Flags form one group of their own, "flag".
public enum IssueTags {
    /// The order groups are shown in; a group not listed comes after, by name.
    public static let groupOrder = ["severity", "effort", "flag", "system", "type", "topic"]

    /// The group of one tag.
    public static func group(of tag: String) -> String {
        tag.firstIndex(of: ":").map { String(tag[..<$0]) } ?? "flag"
    }

    private static let code = Rx("`([^`]+)`")

    /// The tags in a Tags cell: every `code` span, lower case, in order, without repeats.
    public static func parse(cell: String) -> [String] {
        var out: [String] = []
        for match in code.all(cell) {
            let tag = DocsText.trim(match[1] ?? "").lowercased()
            if !tag.isEmpty, !out.contains(tag) { out.append(tag) }
        }
        return out
    }

    /// A filter written as one value: `severity:major,topic:security` → a list of tags.
    public static func parseFilter(_ value: String) -> [String] {
        var out: [String] = []
        for part in value.split(separator: ",") {
            let tag = DocsText.trim(String(part)).lowercased()
            if !tag.isEmpty, !out.contains(tag) { out.append(tag) }
        }
        return out
    }

    /// Whether a row with `tags` passes `filter`. Within a group the tags combine with OR, across
    /// groups with AND: `severity:major`, `severity:minor`, `system:cms` is "Major or Minor, in
    /// the CMS". An empty filter passes everything.
    public static func matches(tags: [String], filter: [String]) -> Bool {
        var wanted: [String: [String]] = [:]
        for tag in filter { wanted[group(of: tag), default: []].append(tag) }
        let have = Set(tags)
        return wanted.values.allSatisfy { $0.contains(where: have.contains) }
    }

    /// Every tag used in `rows`, grouped in `groupOrder`, each group's tags by count then value.
    public static func groups(in rows: [IssueRow]) -> [IssueTagGroup] {
        var order: [String] = [], counts: [String: Int] = [:]
        for row in rows {
            for tag in row.tags {
                if counts[tag] == nil { order.append(tag) }
                counts[tag, default: 0] += 1
            }
        }
        var names: [String] = [], members: [String: [IssueTagCount]] = [:]
        for tag in order {
            let name = group(of: tag)
            if members[name] == nil { names.append(name) }
            let value = name == "flag" ? tag : String(tag.dropFirst(name.count + 1))
            members[name, default: []].append(IssueTagCount(tag: tag, value: value, count: counts[tag] ?? 0))
        }
        let rank = { (name: String) in groupOrder.firstIndex(of: name) ?? groupOrder.count }
        return DocsText.stableSorted(names) { a, b in
            rank(a) != rank(b) ? (rank(a) < rank(b) ? .orderedAscending : .orderedDescending) : DocsText.localeCompare(a, b)
        }.map { name in
            IssueTagGroup(group: name, tags: DocsText.stableSorted(members[name] ?? []) { x, y in
                x.count != y.count ? (x.count > y.count ? .orderedAscending : .orderedDescending) : DocsText.localeCompare(x.value, y.value)
            })
        }
    }
}
