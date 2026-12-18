import Foundation

/// Bundled default skill definitions written into
/// `<projectRoot>/.claude/skills/<name>/` by `ProjectInitializer` on first
/// init. Each skill is a directory containing a `SKILL.md` (frontmatter +
/// body) plus optional sibling files the skill references by relative path.
///
/// Claude Code's skills and slash-commands systems were merged: a skill at
/// `.claude/skills/<name>/SKILL.md` automatically becomes invokable as
/// `/<name>`, with the same description / argument-substitution semantics
/// the older `.claude/commands/<name>.md` layout had. We ship as skills so
/// helper files (e.g. `orc-supervisor`'s `brief.md`, the
/// `orc-app-store-screenshots/template/` tree) live as navigable siblings instead of being
/// inlined into one giant prompt body.
///
/// Bodies live under `Sources/OrchestratorCore/Resources/default-skills/`,
/// copied into the bundle by `Package.swift` and loaded at startup. Sibling
/// files are auto-discovered by listing the directory — adding a new helper
/// to a skill is just dropping the file in alongside `SKILL.md`.
public enum DefaultSkills {
    /// Stable ordering — the re-init flow iterates in this order.
    /// Adding a new skill means adding (a) its slug here and (b) a matching
    /// `Resources/default-skills/<slug>/SKILL.md` (plus any sibling files
    /// the skill body links to).
    private static let names: [String] = [
        "orc-commit",
        "orc-use-audio",
        "orc-x-article",
        "orc-humanizer",
        "orc-openrouter-image",
        "orc-app-store-screenshots",
        "orc-macos-architect",
        "orc-delegate",
        "orc-supervisor",
        "orc-supervisor-setup",
        "orc-investigate",
        "orc-local-models",
    ]

    /// A single bundled skill — its name (used as the directory under
    /// `.claude/skills/`) and every file inside that directory, keyed by
    /// the relative path the file should land at under
    /// `<projectRoot>/.claude/skills/<name>/`. The relative path may contain
    /// sub-directory segments (e.g. `template/src/app/layout.tsx` for
    /// `orc-app-store-screenshots`); the writer creates parent dirs as needed.
    /// `content` is raw bytes, NOT a String — `orc-app-store-screenshots`
    /// ships binary assets (the `mockup.png` iPhone bezel) that a UTF-8
    /// round-trip would corrupt. `isExecutable` mirrors the bundled file's
    /// POSIX exec bit so shipped helper scripts stay runnable after the copy.
    public struct File {
        public let relativePath: String
        public let content: Data
        public let isExecutable: Bool
    }

    public struct Skill {
        public let name: String
        public let files: [File]
    }

    public static let all: [Skill] = names.map { name in
        Skill(name: name, files: loadDirectory(name))
    }

    /// Recursively list every regular file under
    /// `Resources/default-skills/<name>/`, returning each as a `File` with a
    /// directory-relative path (`scripts/xcode/builder.py`), its raw bytes,
    /// and its exec bit. `.copy` (see Package.swift) preserves the
    /// resource subtree verbatim, so nesting survives into `Bundle.module`.
    /// Hidden files ARE included (`orc-app-store-screenshots` ships a
    /// `template/.gitignore` and `.gitkeep` placeholders the scaffold
    /// depends on) — only `.DS_Store` droppings are filtered.
    private static func loadDirectory(_ name: String) -> [File] {
        guard let dirURL = Bundle.coreResources.url(
            forResource: name,
            withExtension: nil,
            subdirectory: "default-skills"
        ) else {
            fatalError("DefaultSkills: missing bundled resource default-skills/\(name)/ — check Package.swift `.copy(\"Resources/default-skills\")` and that Sources/OrchestratorCore/Resources/default-skills/\(name)/SKILL.md exists")
        }
        let fm = FileManager.default
        let rootPath = dirURL.standardizedFileURL.path
        guard let enumerator = fm.enumerator(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            fatalError("DefaultSkills: failed to enumerate \(dirURL.path)")
        }
        var out: [File] = []
        for case let entry as URL in enumerator {
            let isRegular = (try? entry.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
            guard isRegular else { continue }
            guard entry.lastPathComponent != ".DS_Store" else { continue }
            // Relative path = the entry path with the skill dir prefix stripped.
            let full = entry.standardizedFileURL.path
            guard full.hasPrefix(rootPath + "/") else { continue }
            let relative = String(full.dropFirst(rootPath.count + 1))
            let content: Data
            do {
                content = try Data(contentsOf: entry)
            } catch {
                fatalError("DefaultSkills: failed to read \(name)/\(relative): \(error)")
            }
            let isExecutable = fm.isExecutableFile(atPath: full)
            out.append(File(relativePath: relative, content: content, isExecutable: isExecutable))
        }
        out.sort { $0.relativePath < $1.relativePath }
        // Defensive: every shipped skill must have a SKILL.md or the
        // resulting `.claude/skills/<name>/` directory wouldn't be a
        // valid skill at all.
        guard out.contains(where: { $0.relativePath == "SKILL.md" }) else {
            fatalError("DefaultSkills: \(name) is missing SKILL.md")
        }
        return out
    }
}
