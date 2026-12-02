import Foundation

/// Moves files and folders to the Trash and back, for the file tree's
/// Delete (⌘⌫) and its undo. Nothing is ever removed outright: undo puts
/// each item back where it was, from wherever the Trash put it.
public struct FileTrash: Sendable {
    /// One item in the Trash: where it was, and where it is now.
    public struct Move: Equatable, Sendable {
        public let original: String
        public let trashed: String

        public init(original: String, trashed: String) {
            self.original = original
            self.trashed = trashed
        }
    }

    public struct Result: Equatable, Sendable {
        /// What moved (to the Trash, or back from it).
        public var moved: [Move] = []
        /// One line per item that didn't: its name and why.
        public var failures: [String] = []
    }

    /// Moves `url` to the Trash and returns where it landed. The default is
    /// the Finder's Trash; tests pass their own.
    let trashItem: @Sendable (URL) throws -> URL

    public init(trashItem: @escaping @Sendable (URL) throws -> URL = FileTrash.systemTrash) {
        self.trashItem = trashItem
    }

    public static let systemTrash: @Sendable (URL) throws -> URL = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        guard let landed = resulting as URL? else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The Trash didn't say where it put it."])
        }
        return landed
    }

    /// The paths to move: each once, and none inside another selected
    /// folder (the folder takes it along).
    public static func topLevel(_ paths: [String]) -> [String] {
        let unique = Array(Set(paths)).sorted()
        var out: [String] = []
        for path in unique where !out.contains(where: { path.hasPrefix($0 + "/") }) {
            out.append(path)
        }
        return out
    }

    /// Moves the top-level `paths` to the Trash; an item that can't go is
    /// reported and the rest still move.
    public func moveToTrash(_ paths: [String]) -> Result {
        var result = Result()
        for path in Self.topLevel(paths) {
            do {
                let landed = try trashItem(URL(fileURLWithPath: path))
                result.moved.append(Move(original: path, trashed: landed.path))
            } catch {
                result.failures.append("\((path as NSString).lastPathComponent): \(error.localizedDescription)")
            }
        }
        return result
    }

    /// Puts trashed items back. One whose place is taken now, or that left
    /// the Trash (emptied), stays where it is and is reported.
    public func restore(_ moves: [Move]) -> Result {
        let fm = FileManager.default
        var result = Result()
        for move in moves {
            let name = (move.original as NSString).lastPathComponent
            guard fm.fileExists(atPath: move.trashed) else {
                result.failures.append("\(name): no longer in the Trash")
                continue
            }
            guard !fm.fileExists(atPath: move.original) else {
                result.failures.append("\(name): something else is there now")
                continue
            }
            do {
                try fm.createDirectory(atPath: (move.original as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try fm.moveItem(atPath: move.trashed, toPath: move.original)
                result.moved.append(move)
            } catch {
                result.failures.append("\(name): \(error.localizedDescription)")
            }
        }
        return result
    }
}
