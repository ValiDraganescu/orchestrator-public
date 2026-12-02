import Foundation
import SwiftTerm

/// Finds Claude Code's edit diffs in a terminal so the view can fold them.
/// Claude prints every finished edit the same way:
///
///     ⏺ Update(Sources/App.swift)
///       ⎿  Added 4 lines, removed 1 line
///            12 -    let a = 1
///            12 +    let a = 2
///            13      return a
///
/// The tool row, the `⎿` summary under it, then the numbered diff rows,
/// indented past the summary. A file another tool changed (a Bash script,
/// a formatter) gets its diff under that tool's output instead, behind a
/// row of its own:
///
///     ⏺ Bash(python3 edit.py)
///       ⎿  Updated Package.swift (+29 -17)
///             9  let mode = .v5
///            10 +let flags = [ … ]
///
/// That row is the summary by itself, whatever tool sits above it. The fold hides the diff rows and leaves the
/// two rows above it, so the transcript still says what changed. A diff
/// Claude asks permission for is drawn differently (no `⎿` summary), so it
/// is never folded: you always see what you're approving.
public final class ClaudeDiffFolder: TerminalRowFolder {
    public static let shared = ClaudeDiffFolder()

    enum Kind: UInt8 {
        case other = 0
        case tool
        case summary
        case indented
        /// `⎿  Updated <path> (+29 -17)`: a summary that needs no tool row.
        case change
    }

    /// Claude's file-writing tools.
    static let tools = ["Update(", "Write(", "Edit(", "MultiEdit(", "Create(", "NotebookEdit("]
    /// Diff rows start past the summary's text (column 5).
    static let bodyIndent = 6

    public func rowKind(_ text: String) -> UInt8 {
        Self.kind(of: text).rawValue
    }

    static func kind(of text: String) -> Kind {
        var indent = 0
        var first: Character?
        // Claude places text with cursor moves, so its gaps are often empty
        // cells (NUL), not spaces.
        for character in text {
            if character == " " || character == "\u{00A0}" || character == "\u{0}" {
                indent += 1
            } else {
                first = character
                break
            }
        }
        guard let first else { return .other }
        if indent == 0, first == "⏺" || first == "●" {
            let rest = text.dropFirst().drop(while: { $0 == " " || $0 == "\u{00A0}" || $0 == "\u{0}" })
            return tools.contains(where: { rest.hasPrefix($0) }) ? .tool : .other
        }
        if indent < bodyIndent, isChangeSummary(text) { return .change }
        if first == "⎿", indent < bodyIndent { return .summary }
        return indent >= bodyIndent ? .indented : .other
    }

    /// `Updated Package.swift (+29 -17)` (also Created / Wrote), after an
    /// optional `⎿`.
    private static let changeSummary = try! NSRegularExpression(
        pattern: #"^[\s\x{0}\x{A0}]*(?:⎿[\s\x{0}\x{A0}]+)?(?:Updated|Created|Wrote) \S.* \(\+\d+ -\d+\)[\s\x{0}]*$"#
    )

    static func isChangeSummary(_ text: String) -> Bool {
        changeSummary.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    public func folds(in kinds: [UInt8]) -> [TerminalRowFold] {
        Self.folds(in: kinds)
    }

    static func folds(in kinds: [UInt8]) -> [TerminalRowFold] {
        let tool = Kind.tool.rawValue, summary = Kind.summary.rawValue, indented = Kind.indented.rawValue
        let change = Kind.change.rawValue
        var folds: [TerminalRowFold] = []
        var i = 0
        while i < kinds.count {
            if kinds[i] == change {
                var end = i + 1
                while end < kinds.count, kinds[end] == indented { end += 1 }
                if end > i + 1 { folds.append(TerminalRowFold(summaryRow: i, hidden: (i + 1)..<end)) }
                i = end
                continue
            }
            guard kinds[i] == tool else { i += 1; continue }
            // A long path can wrap the tool row onto a second row.
            var s = i + 1
            if s < kinds.count, kinds[s] != summary, s + 1 < kinds.count, kinds[s + 1] == summary { s += 1 }
            if s < kinds.count, kinds[s] == change { i = s; continue }
            guard s < kinds.count, kinds[s] == summary else { i += 1; continue }
            var end = s + 1
            while end < kinds.count, kinds[end] == indented { end += 1 }
            if end > s + 1 {
                folds.append(TerminalRowFold(summaryRow: s, hidden: (s + 1)..<end))
            }
            i = end
        }
        return folds
    }

    public func label(hiddenRows: Int, expanded: Bool) -> String {
        expanded ? "▾ hide diff" : "▸ show diff (\(hiddenRows) \(hiddenRows == 1 ? "line" : "lines"))"
    }
}
