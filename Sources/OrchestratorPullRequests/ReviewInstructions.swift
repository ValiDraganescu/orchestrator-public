import Foundation
import OrchestratorCore

// How reviews are done: the reviewer's instructions, served by the
// `pr_review_instructions` MCP tool and read fresh on every call, so an
// edit reaches every project and every running reviewer at once, with no
// release and no restart. Two plain files under App Support, edited in
// Settings → Pull Requests or directly:
//
//   <App Support>/pr-review/instructions.md          every project
//   <App Support>/pr-review/projects/<project id>.md  one project's extra
//
// The tool joins them: the shared text, then the project's extra under its
// own heading. The shared file is written from `ReviewInstructions.defaultText`
// the first time it is read; "Reset to default" writes it again.
//
// Backups: `pr-review/backups/<file>-<timestamp>.md`, never deleted, one
// per version that settles. A read backs up text its newest backup doesn't
// hold (so an edit made to the file directly is kept by the next read); a
// write backs up the text it replaces unless that text is a keystroke old
// (written under `settleTime` ago); Settings calls `snapshot` when typing
// pauses, so the version you stop at is kept before anything replaces it.

public struct ReviewInstructions: Sendable {
    public let directory: URL
    /// Test seam.
    var now: @Sendable () -> Date = { Date() }
    static let settleTime: TimeInterval = 60

    public init(directory: URL) {
        self.directory = directory
    }

    public var backupsURL: URL { directory.appendingPathComponent("backups") }

    public var sharedURL: URL { directory.appendingPathComponent("instructions.md") }

    public func projectURL(_ projectID: UUID) -> URL {
        directory.appendingPathComponent("projects/\(projectID.uuidString).md")
    }

    /// The shared instructions; the default is written on first read.
    public func shared() -> String {
        if let text = try? String(contentsOf: sharedURL, encoding: .utf8) {
            backUp(sharedURL, text: text)
            return text
        }
        try? write(Self.defaultText, to: sharedURL)
        return Self.defaultText
    }

    public func setShared(_ text: String) throws {
        try write(text, to: sharedURL)
    }

    @discardableResult
    public func resetShared() throws -> String {
        try write(Self.defaultText, to: sharedURL)
        return Self.defaultText
    }

    /// The project's extra instructions, empty when it has none.
    public func projectExtra(_ projectID: UUID) -> String {
        let url = projectURL(projectID)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        backUp(url, text: text)
        return text
    }

    /// Blank text removes the project's file.
    public func setProjectExtra(_ projectID: UUID, _ text: String) throws {
        let url = projectURL(projectID)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let old = try? String(contentsOf: url, encoding: .utf8) else { return }
            backUp(url, text: old)
            try FileManager.default.removeItem(at: url)
            return
        }
        try write(text, to: url)
    }

    /// What the reviewer gets: the shared text, then the project's extra.
    public func combined(projectID: UUID, projectName: String?) -> String {
        let shared = shared().trimmingCharacters(in: .whitespacesAndNewlines)
        let extra = projectExtra(projectID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !extra.isEmpty else { return shared }
        let name = projectName.map { " (\($0))" } ?? ""
        return shared + "\n\n## This project\(name)\n\nThe operator's instructions for this repository. Where they conflict with the ones above, these win.\n\n" + extra
    }

    private func write(_ text: String, to url: URL) throws {
        if let old = try? String(contentsOf: url, encoding: .utf8) {
            guard old != text else { return }
            let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            if modified.map({ now().timeIntervalSince($0) >= Self.settleTime }) ?? true { backUp(url, text: old) }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Backups of one file (`instructions` or a project id), newest first.
    public func backups(of url: URL) -> [URL] {
        let stem = url.deletingPathExtension().lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: backupsURL.path)) ?? []
        return names.filter { $0.hasPrefix(stem + "-") && $0.hasSuffix(".md") }.sorted(by: >)
            .map { backupsURL.appendingPathComponent($0) }
    }

    /// Every file's current text kept, where its newest backup differs.
    public func snapshot() {
        var files = [sharedURL]
        let projects = directory.appendingPathComponent("projects")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] where name.hasSuffix(".md") {
            files.append(projects.appendingPathComponent(name))
        }
        for url in files {
            if let text = try? String(contentsOf: url, encoding: .utf8) { backUp(url, text: text) }
        }
    }

    /// `text` (the file's content) copied to the backups, unless the newest
    /// backup already holds it.
    private func backUp(_ url: URL, text: String) {
        if let newest = backups(of: url).first, (try? String(contentsOf: newest, encoding: .utf8)) == text { return }
        let name = "\(url.deletingPathExtension().lastPathComponent)-\(Self.stamp.string(from: now())).md"
        do {
            try FileManager.default.createDirectory(at: backupsURL, withIntermediateDirectories: true)
            try text.write(to: backupsURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
        } catch {
            Log.info("ReviewInstructions: backup of \(url.lastPathComponent) failed: \(error)")
        }
    }

    /// Sorts as it reads; no colons, so it is a valid file name everywhere.
    nonisolated(unsafe) static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss.SSS'Z'"
        return f
    }()
}
