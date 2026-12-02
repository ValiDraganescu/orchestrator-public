import Foundation

/// Why set up or migrate refused or failed. Every refusal leaves the
/// repository as it was.
public enum DocsCheckoutError: LocalizedError, Equatable {
    case notAGitRepository(String)
    case invalidFolder(String)
    /// `setUp` on a project whose default branch tracks docs under the legacy folder: migrate instead.
    case legacyFolder(folder: String, branch: String)
    /// `setUp` found files in the folder that no branch tracks.
    case folderNotEmpty(String)
    case notOnDefaultBranch(current: String?, defaultBranch: String)
    /// Tracked files under the folder with uncommitted changes.
    case uncommittedChanges([String])
    /// `project-docs` (or `origin/project-docs`) is already there.
    case branchExists(String)
    /// Tracked files under the folder that aren't docs (paths relative to the folder).
    case unexpectedFiles([String])
    case nothingToMigrate(folder: String, branch: String)
    /// A code branch (local or remote) tracks files under the docs folder, so
    /// checking it out would write over the docs. Pick another folder.
    case folderTrackedByBranches(folder: String, branches: [String])
    case gitFailed(step: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .notAGitRepository(let path):
            return "\(path) is not a git repository."
        case .invalidFolder(let folder):
            return "\"\(folder)\" can't be the docs folder: it has to be a plain path inside the project."
        case .legacyFolder(let folder, let branch):
            return "\(branch) already tracks the docs under \(folder)/. Migrate them to the \(ProjectDocs.branch) branch instead of setting up from nothing."
        case .folderNotEmpty(let path):
            return "\(path) already holds files. Move them away first, then set up the docs."
        case .notOnDefaultBranch(let current, let defaultBranch):
            return "The main checkout is on \(current ?? "a detached HEAD"), not \(defaultBranch). Switch it to \(defaultBranch) to migrate the docs."
        case .uncommittedChanges(let paths):
            return "The docs folder has uncommitted changes. Commit or discard them first:\n" + DocsCheckoutError.list(paths)
        case .branchExists(let name):
            return "The branch \(name) already exists, so there is nothing to migrate into. Set up the docs from it instead."
        case .unexpectedFiles(let paths):
            return "The docs folder tracks files that are not docs (only features/, knowledge/, issues/, app/ and project.md move). Move these out first:\n"
                + DocsCheckoutError.list(paths)
        case .nothingToMigrate(let folder, let branch):
            return "\(branch) tracks no files under \(folder)/."
        case .folderTrackedByBranches(let folder, let branches):
            return "\(folder)/ can't hold the docs: these branches track files there, and checking one out would write over the docs. Pick another folder:\n"
                + DocsCheckoutError.list(branches)
        case .gitFailed(let step, let detail):
            return detail.isEmpty ? "git failed: \(step)." : "git failed: \(step).\n\(detail)"
        }
    }

    private static func list(_ paths: [String], limit: Int = 20) -> String {
        var lines = paths.prefix(limit).map { "  \($0)" }
        if paths.count > limit { lines.append("  … and \(paths.count - limit) more") }
        return lines.joined(separator: "\n")
    }
}
