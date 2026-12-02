import Foundation

/// A request to show a place in a file: Search Everywhere opening a hit.
/// `line` nil only focuses the editor.
public struct EditorJump: Equatable, Sendable {
    public let id: UUID
    /// Absolute path of the file the jump is for.
    public let path: String
    /// 1-based.
    public let line: Int?
    /// The match inside the line, in UTF-16 units.
    public let utf16Column: Int
    public let utf16Length: Int
    /// An editor built later (switching project and back) ignores an old
    /// jump instead of replaying it and taking the focus.
    public let issuedAt: Date

    public var isFresh: Bool { Date().timeIntervalSince(issuedAt) < 5 }

    public init(path: String, line: Int? = nil, utf16Column: Int = 0, utf16Length: Int = 0) {
        self.id = UUID()
        self.path = path
        self.line = line
        self.utf16Column = utf16Column
        self.utf16Length = utf16Length
        self.issuedAt = Date()
    }
}
