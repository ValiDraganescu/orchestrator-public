import Foundation

/// The files a fresh docs checkout starts with. Never overwrites: a folder or
/// file that is already there is left alone.
enum DocsSeed {
    /// What the docs branch never carries: page shots, and what the OS and
    /// editors drop into a folder.
    static let ignored = ["shots/", ".DS_Store", "Thumbs.db", "*.swp"]
    /// The same droppings as pathspecs, for finding ones a commit already tracks.
    static let droppingPathspecs = [":(glob)**/.DS_Store", ":(glob)**/Thumbs.db", ":(glob)**/*.swp"]

    /// `features/`, `knowledge/`, `issues/` (the bundled template) and a
    /// `.gitignore` with `ignored`.
    /// `profile`, when that file exists and the docs have no `project.md`, becomes it.
    static func seed(_ docs: URL, profile: URL? = nil) throws {
        let fm = FileManager.default
        do {
            let target = docs.appendingPathComponent("project.md")
            if let profile, fm.fileExists(atPath: profile.path), !fm.fileExists(atPath: target.path) {
                try fm.copyItem(at: profile, to: target)
            }
            for name in ["features", "knowledge"] {
                let folder = docs.appendingPathComponent(name, isDirectory: true)
                guard !fm.fileExists(atPath: folder.path) else { continue }
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                // git tracks no empty folder.
                try Data().write(to: folder.appendingPathComponent(".gitkeep"))
            }
            let issues = docs.appendingPathComponent("issues", isDirectory: true)
            if !fm.fileExists(atPath: issues.path) {
                if let template = issuesTemplate() {
                    try fm.copyItem(at: template, to: issues)
                } else {
                    try fm.createDirectory(at: issues, withIntermediateDirectories: true)
                    try Data().write(to: issues.appendingPathComponent(".gitkeep"))
                }
            }
            try ensureIgnores(docs)
        } catch {
            throw DocsCheckoutError.gitFailed(step: "write the first docs files", detail: error.localizedDescription)
        }
    }

    /// `Resources/template/issues` in the target's bundle.
    static func issuesTemplate() -> URL? {
        guard let url = Bundle.docsResources.url(forResource: "Resources", withExtension: nil)?
            .appendingPathComponent("template/issues", isDirectory: true),
            FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Adds the lines of `ignored` that `<docs>/.gitignore` lacks; the rest of
    /// the file is kept. Writes nothing when every line is there. Returns
    /// whether it wrote.
    @discardableResult
    static func ensureIgnores(_ docs: URL) throws -> Bool {
        let file = docs.appendingPathComponent(".gitignore")
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let present = Set(text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        let missing = ignored.filter { !present.contains($0) }
        guard !missing.isEmpty else { return false }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += missing.joined(separator: "\n") + "\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        return true
    }
}
