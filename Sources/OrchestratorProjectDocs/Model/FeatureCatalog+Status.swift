import Foundation

/// Marking a feature done (or not) by hand: rewrites the `**Status**` line of its `feature.md`.
extension FeatureCatalog {
    /// What a hand-marked Done status keeps of the one it replaced: `… (was: Approval)`.
    private static let wasSuffix = Rx(#"\s*\(was: (.*)\)\s*$"#)
    private static let statusValue = Rx(#"(\*\*Status\*\*:[ \t]*)([^\n]*)"#)
    private static let startedLineEnd = Rx(#"^[^\n]*\*\*Started\*\*:[^\n]*$"#, .anchorsMatchLines)
    private static let headingLineEnd = Rx(#"^#\s+[^\n]*$"#, .anchorsMatchLines)

    /// The status a feature gets when the operator marks it done: `Done: marked by hand
    /// 2026-11-23 (was: Approval)`, so marking it not done again can put the old one back.
    static func doneStatus(from old: String, now: Date) -> String {
        let day = String(startedStamp(now).prefix(10))
        let kept = DocsText.trim(old)
        return kept.isEmpty ? "Done: marked by hand \(day)" : "Done: marked by hand \(day) (was: \(kept))"
    }

    /// The status a done feature gets back: the one a hand-marked Done kept, else `Review`.
    static func undoneStatus(from done: String) -> String {
        if let was = wasSuffix.first(done)?[1].map(DocsText.trim), !was.isEmpty { return was }
        return "Review"
    }

    /// Sets the feature's status to Done (keeping the old status to come back to), or back from
    /// Done. Adds a `**Status**` line under `**Started**` (else the heading) when there is none.
    /// Returns the feature as read again. Throws when the feature has no folder.
    @discardableResult
    public func setDone(_ done: Bool, feature id: String, now: Date = Date()) throws -> Feature {
        let folder = try existingFolder(of: id)
        let file = folder.appendingPathComponent("feature.md")
        let text = DocsText.read(file) ?? "# \(id)\n"
        guard let current = feature(id) else { throw DocsModelError.noFeature(id) }
        guard current.isDone != done else { return current }
        let old = current.status
        let status = done ? Self.doneStatus(from: old, now: now) : Self.undoneStatus(from: old)
        let updated: String
        if let match = Self.statusValue.first(text) {
            let range = match.result.range(at: 2)
            updated = (text as NSString).replacingCharacters(in: range, with: status)
        } else {
            let line = "- **Status**: \(status)"
            let after = Self.startedLineEnd.first(text) ?? Self.headingLineEnd.first(text)
            if let after {
                let end = after.range.location + after.range.length
                updated = (text as NSString).replacingCharacters(in: NSRange(location: end, length: 0), with: "\n" + line)
            } else {
                updated = line + "\n\n" + text
            }
        }
        try Data(updated.utf8).write(to: file, options: .atomic)
        guard let feature = feature(id) else { throw DocsModelError.noFeature(id) }
        return feature
    }
}
