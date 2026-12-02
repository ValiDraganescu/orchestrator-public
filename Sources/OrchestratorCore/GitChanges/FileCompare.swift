import Foundation
import OrchestratorShared

/// Two files compared line by line (`git diff --no-index`, which works
/// outside any repository): the tree's "Compare Files" and "Compare with
/// Clipboard". Runs git synchronously: call it off the main actor.
public enum FileCompare {
    public enum Result: Equatable, Sendable {
        case diff(FileDiff)
        case identical
        case failed(String)
    }

    /// `left` → `right` (both absolute). `languagePath` names the file the
    /// lines are colored as. `context`: lines around each change, or
    /// `FileDiff.wholeFileContext` for the whole file.
    public static func compare(left: String, right: String, languagePath: String, context: Int = 3) -> Result {
        let folder = (left as NSString).deletingLastPathComponent
        let r = Worktrees.runGit(
            args: ["--no-optional-locks", "diff", "--no-index", "--no-color", "--no-ext-diff", "-U\(context)", "--", left, right],
            cwd: folder)
        // `--no-index` exits 1 when the files differ, 0 when they don't.
        switch r.exit {
        case 0: return .identical
        case 1 where r.stdout.isEmpty:
            // An unreadable or missing file is exit 1 too, with no diff.
            let message = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(message.isEmpty ? "git diff found nothing to compare" : message)
        case 1:
            let diff = UnifiedDiff.parse(r.stdout, path: languagePath)
            return diff.isEmpty ? .identical : .diff(diff)
        default:
            let message = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(message.isEmpty ? "git diff exited \(r.exit)" : message)
        }
    }

    /// The clipboard's text in a temporary file, to compare a file against.
    /// Named after `like` so the extension (and so the colors) match.
    public static func writeClipboardText(_ text: String, like path: String) throws -> String {
        let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("orchestrator-compare")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let ext = (path as NSString).pathExtension
        let name = "clipboard-\(UUID().uuidString.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)")
        let file = (folder as NSString).appendingPathComponent(name)
        try text.write(toFile: file, atomically: true, encoding: .utf8)
        return file
    }
}
