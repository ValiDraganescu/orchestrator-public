import Foundation

/// Where a comment points. Every field is optional; a field that isn't set is not written.
public struct CommentAnchor: Sendable, Equatable {
    /// The tab's id: `decisions`, `design`, `info`…
    public var tab: String?
    /// The readable path: "Decisions › D18: Spikes before the build › "Choice: T0 measures…"".
    public var label: String?
    /// The heading id the comment sits under: `d18`.
    public var heading: String?
    /// The text of the element commented on.
    public var text: String?
    /// The design screen's file, for a comment on a screen.
    public var screen: String?
    /// The CSS selector of the element on a design screen.
    public var selector: String?

    public init(tab: String? = nil, label: String? = nil, heading: String? = nil, text: String? = nil, screen: String? = nil, selector: String? = nil) {
        self.tab = tab
        self.label = label
        self.heading = heading
        self.text = text
        self.screen = screen
        self.selector = selector
    }

    /// Where it points, in a few words: the label, else the tab, else "feature".
    public var summary: String {
        if let label, !label.isEmpty { return label }
        if let tab, !tab.isEmpty { return tab }
        return "feature"
    }
}

/// One reply under a comment.
public struct CommentReply: Sendable, Equatable {
    /// ISO 8601 with milliseconds, UTC: `2026-11-07T23:08:31.883Z`.
    public let at: String
    /// `you` for the operator, else the agent's name (`Claude`).
    public let author: String
    public let body: String

    public var date: Date? { CommentStore.date(at) }
    public var isFromOperator: Bool { author == CommentStore.operatorAuthor }
}

/// One comment on a feature, with its replies.
public struct DocComment: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable {
        case open, resolved
    }

    /// `c1`, `c2`, …: unique in the feature, never reused while the comment exists.
    public let id: String
    /// ISO 8601 with milliseconds, UTC.
    public let at: String
    public let author: String
    public let anchor: CommentAnchor
    public let body: String
    public let status: Status
    public let replies: [CommentReply]

    public var date: Date? { CommentStore.date(at) }
    public var isOpen: Bool { status == .open }
    public var isFromOperator: Bool { author == CommentStore.operatorAuthor }

    /// Open, and the last word is the operator's: an agent owes an answer.
    public var isWaitingForAgent: Bool {
        isOpen && (replies.last?.author ?? author) == CommentStore.operatorAuthor
    }

    init(_ json: OrderedJSON) {
        let text = { (value: OrderedJSON?) -> String in
            switch value {
            case .string(let string)?: return string
            case .number(let number)?: return number
            default: return ""
            }
        }
        id = text(json["id"])
        at = text(json["at"])
        author = text(json["author"])
        let anchorJSON = json["anchor"]
        anchor = CommentAnchor(
            tab: anchorJSON?["tab"]?.string, label: anchorJSON?["label"]?.string, heading: anchorJSON?["heading"]?.string,
            text: anchorJSON?["text"]?.string, screen: anchorJSON?["screen"]?.string, selector: anchorJSON?["selector"]?.string
        )
        body = text(json["body"])
        status = json["status"]?.string == Status.resolved.rawValue ? .resolved : .open
        replies = (json["replies"]?.array ?? []).map { CommentReply(at: text($0["at"]), author: text($0["author"]), body: text($0["body"])) }
    }
}
