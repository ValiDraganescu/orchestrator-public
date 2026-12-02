import Foundation

/// Structured representation of a Claude Code subagent's YAML frontmatter.
///
/// Deliberately hand-rolled (no external YAML dep) because the frontmatter
/// surface is tiny and well-specified: 4 canonical keys plus optional extras,
/// single-line scalar values only. A real YAML parser would be overkill and
/// would drag a transitive dependency into every SwiftPM target.
public struct SubagentFrontmatter: Hashable {
    public var name: String
    public var description: String
    /// nil means the subagent inherits the parent's full toolset (omitted key).
    public var tools: [String]?
    /// One of `inherit`, `sonnet`, `opus`, `haiku`, or a model id. nil = omitted.
    public var model: String?
    /// Every parsed `key: value` pair, preserved for round-tripping unknown
    /// fields (skills, disallowedTools, etc.). The four canonical keys are
    /// mirrored here too.
    public var raw: [String: String]
}

public enum SubagentFrontmatterError: Error, LocalizedError {
    case missingFrontmatter
    case malformedFrontmatter(line: Int, detail: String)
    case missingRequiredField(String)
    /// `name` violated `^[a-z][a-z0-9-]*$`.
    case invalidName(String)

    public var errorDescription: String? {
        switch self {
        case .missingFrontmatter:
            return "missing frontmatter: file must start with a `---` fence"
        case .malformedFrontmatter(let line, let detail):
            return "malformed frontmatter at line \(line): \(detail)"
        case .missingRequiredField(let name):
            return "missing required frontmatter field: \(name)"
        case .invalidName(let name):
            return "invalid subagent name '\(name)' (must match ^[a-z][a-z0-9-]*$)"
        }
    }
}

public enum SubagentFrontmatterParser {
    private static let nameRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"^[a-z][a-z0-9-]*$"#)
    }()

    private static let kvLineRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"^([a-zA-Z_][a-zA-Z0-9_]*):\s*(.*)$"#)
    }()

    /// Splits a `.md` file into parsed frontmatter + body.
    ///
    /// Rules:
    /// - First non-empty line must be exactly `---`. Otherwise `missingFrontmatter`.
    /// - Scan until the next `---` on its own line. Blank lines inside are skipped.
    /// - Each non-blank line must match `key: value`. Otherwise `malformedFrontmatter`.
    /// - Multi-line values are NOT supported in v1.
    /// - `tools`, if present, is split on `,` and trimmed.
    /// - `name` must match `^[a-z][a-z0-9-]*$`.
    /// - `description` is required.
    /// - Body is everything after the closing `---`, with a single leading newline trimmed.
    public static func parse(_ content: String) throws -> (SubagentFrontmatter, body: String) {
        let lines = content.components(separatedBy: "\n")

        // Find the opening fence, skipping leading blank lines.
        var i = 0
        while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
            i += 1
        }
        guard i < lines.count, lines[i].trimmingCharacters(in: .whitespaces) == "---" else {
            throw SubagentFrontmatterError.missingFrontmatter
        }
        let openFenceLine = i
        i += 1

        // Scan to the closing fence.
        var raw: [String: String] = [:]
        var closed = false
        while i < lines.count {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                closed = true
                i += 1
                break
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                i += 1
                continue
            }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let m = kvLineRegex.firstMatch(in: line, range: range),
                  m.numberOfRanges == 3,
                  let kRange = Range(m.range(at: 1), in: line),
                  let vRange = Range(m.range(at: 2), in: line) else {
                throw SubagentFrontmatterError.malformedFrontmatter(
                    line: i + 1,
                    detail: "expected `key: value`, got: \(line)"
                )
            }
            let key = String(line[kRange])
            let value = String(line[vRange]).trimmingCharacters(in: .whitespaces)
            raw[key] = value
            i += 1
        }
        guard closed else {
            throw SubagentFrontmatterError.malformedFrontmatter(
                line: openFenceLine + 1,
                detail: "unterminated frontmatter (missing closing `---`)"
            )
        }

        guard let name = raw["name"], !name.isEmpty else {
            throw SubagentFrontmatterError.missingRequiredField("name")
        }
        let nameRange = NSRange(name.startIndex..<name.endIndex, in: name)
        guard nameRegex.firstMatch(in: name, range: nameRange) != nil else {
            throw SubagentFrontmatterError.invalidName(name)
        }
        guard let description = raw["description"], !description.isEmpty else {
            throw SubagentFrontmatterError.missingRequiredField("description")
        }

        let tools: [String]? = raw["tools"].map { value in
            value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let model = raw["model"]

        // Body: everything from here to the end, with a single leading newline trimmed.
        let remaining = lines[i...].joined(separator: "\n")
        let body: String
        if remaining.hasPrefix("\n") {
            body = String(remaining.dropFirst())
        } else {
            body = remaining
        }

        let fm = SubagentFrontmatter(
            name: name,
            description: description,
            tools: tools,
            model: model,
            raw: raw
        )
        return (fm, body)
    }

    /// Validates content by parsing it and returns the parsed frontmatter.
    /// Used as a pre-write gate by `SubagentStore.create/update` and by
    /// `ProjectInitializer` when writing bundled defaults.
    @discardableResult
    public static func validate(_ content: String) throws -> SubagentFrontmatter {
        let (fm, _) = try parse(content)
        return fm
    }

    /// Serialize frontmatter + body back to a Claude-subagent `.md`.
    /// Canonical key order: name, description, tools, model, then any other
    /// raw keys alphabetically. `tools` is rendered as a comma-separated
    /// inline list (YAML flow scalar), matching what we accept on parse.
    public static func render(_ fm: SubagentFrontmatter, body: String) -> String {
        var lines: [String] = ["---"]
        var emitted = Set<String>()

        func emit(_ key: String, _ value: String) {
            lines.append("\(key): \(value)")
            emitted.insert(key)
        }

        emit("name", fm.name)
        emit("description", fm.description)
        if let tools = fm.tools, !tools.isEmpty {
            emit("tools", tools.joined(separator: ", "))
        }
        if let model = fm.model, !model.isEmpty {
            emit("model", model)
        }

        let extras = fm.raw.keys
            .filter { !emitted.contains($0) }
            .sorted()
        for key in extras {
            if let value = fm.raw[key] {
                lines.append("\(key): \(value)")
            }
        }

        lines.append("---")
        lines.append("")
        lines.append(body)
        return lines.joined(separator: "\n")
    }
}
