import AppKit
import OrchestratorDatabases

/// What ⌘↩ runs: the selection when there is one, else the statement the
/// caret is in (`SQLScript.statement(atUTF16:in:)`), else the whole text.
/// `CodeEditor` doesn't publish its selection, so it is read from the key
/// window's first responder at the moment of the run, and only when that
/// text view holds this console's text.
enum EditorCaret {
    enum Target: Equatable {
        case selection(String)
        case statement(String)
        case all(String)

        var sql: String {
            switch self {
            case .selection(let s), .statement(let s), .all(let s): return s
            }
        }

        var label: String {
            switch self {
            case .selection: return "the selection"
            case .statement: return "the statement at the caret"
            case .all: return "the whole console"
            }
        }
    }

    @MainActor
    static func target(in text: String) -> Target {
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.string == text else {
            return SQLScript.statementSpans(text).count == 1 ? .statement(SQLScript.split(text).first ?? text) : .all(text)
        }
        let range = tv.selectedRange()
        let ns = text as NSString
        if range.length > 0, NSMaxRange(range) <= ns.length {
            let selected = ns.substring(with: range)
            if !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .selection(selected) }
        }
        if let hit = SQLScript.statement(atUTF16: range.location, in: text) { return .statement(hit.sql) }
        return .all(text)
    }
}
