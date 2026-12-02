import Foundation

/// New File… / New Folder… in the file tree: an empty file or a folder
/// under a folder of the checkout. The name may hold `/` (`a/b/c.swift`),
/// and the folders on the way are made too. Nothing is ever overwritten.
public enum FileCreate {
    public enum Kind: Sendable {
        case file
        case folder
    }

    public struct Failure: Error, Equatable, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Why `name` can't be made in `folder`, or nil when it can. Cheap
    /// (one `stat`), so the sheet checks it as the name is typed.
    public static func problem(name: String, in folder: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Type a name." }
        if trimmed.hasPrefix("/") { return "The name can't start with /." }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains(where: { $0.isEmpty }) { return "The name has an empty part (//)." }
        if parts.contains(where: { $0 == "." || $0 == ".." }) { return "The name can't hold . or .. parts." }
        if trimmed.contains("\0") { return "The name can't hold a NUL." }
        if FileManager.default.fileExists(atPath: target(name: trimmed, in: folder)) {
            return "“\(trimmed)” already exists here."
        }
        return nil
    }

    /// The absolute path `name` makes in `folder`.
    public static func target(name: String, in folder: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (folder.hasSuffix("/") ? folder : folder + "/") + trimmed
    }

    /// Makes it and returns its path. Throws with `problem`'s message, or
    /// the file system's.
    @discardableResult
    public static func create(_ kind: Kind, name: String, in folder: String) throws -> String {
        if let problem = problem(name: name, in: folder) { throw Failure(message: problem) }
        let path = target(name: name, in: folder)
        let fm = FileManager.default
        do {
            switch kind {
            case .folder:
                try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
            case .file:
                try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                // `.withoutOverwriting`: a file that appeared since the check stays.
                try Data().write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
            }
        } catch {
            throw Failure(message: error.localizedDescription)
        }
        return path
    }

    /// The first path `create` makes that didn't exist before, the one to
    /// trash to undo it all: `a` for `a/b/c.swift` when `a` is new.
    public static func topmostNew(name: String, in folder: String) -> String {
        let fm = FileManager.default
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var path = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        for part in trimmed.split(separator: "/") {
            path += "/" + part
            if !fm.fileExists(atPath: path) { return path }
        }
        return path
    }
}
