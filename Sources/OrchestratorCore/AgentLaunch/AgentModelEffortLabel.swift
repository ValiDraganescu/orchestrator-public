import Foundation

/// How an agent terminal's model and effort read in compact lists (the
/// worktree picker's agent lines): short chips, with a quiet "default" when
/// no flag was passed, so the CLI's own default (or the agent file's
/// frontmatter) is in effect. Pure: body-safe, no files read.
public enum AgentModelEffortLabel {
    /// One chip. `isDefault` = nothing was set; drawn quieter.
    public struct Part: Equatable, Sendable {
        public let text: String
        public let isDefault: Bool

        public init(_ text: String, isDefault: Bool = false) {
            self.text = text
            self.isDefault = isDefault
        }
    }

    /// The chips for one agent: the model, then the effort. With neither
    /// set, one quiet "default"; an unset effort beside a set model shows
    /// nothing (the tooltip says it); an unset model beside a set effort
    /// reads "default" first, so the effort chip never stands alone.
    public static func parts(model: String?, effort: String?) -> [Part] {
        let m = model.map(shortModel).flatMap { $0.isEmpty ? nil : $0 }
        let e = effort.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.flatMap { $0.isEmpty ? nil : $0 }
        switch (m, e) {
        case (nil, nil): return [Part("default", isDefault: true)]
        case (let m?, nil): return [Part(m)]
        case (nil, let e?): return [Part("default", isDefault: true), Part(e)]
        case (let m?, let e?): return [Part(m), Part(e)]
        }
    }

    /// A model id as a chip: `claude-` and a trailing date dropped, a
    /// version's dashes as dots (`claude-opus-4-8-20260101` → `opus 4.8`).
    /// Aliases (`opus`, `sonnet[1m]`) and other engines' ids (`grok-4.7`)
    /// stay as they are.
    public static func shortModel(_ model: String) -> String {
        var s = model.trimmingCharacters(in: .whitespaces).lowercased()
        guard s.hasPrefix("claude-") else { return s }
        s.removeFirst("claude-".count)
        var pieces = s.split(separator: "-").map(String.init)
        if let last = pieces.last, last.count == 8, last.allSatisfy(\.isNumber) { pieces.removeLast() }
        guard let firstNumber = pieces.firstIndex(where: { $0.first?.isNumber == true }), firstNumber > 0 else {
            return pieces.joined(separator: "-")
        }
        let name = pieces[..<firstNumber].joined(separator: "-")
        let version = pieces[firstNumber...].joined(separator: ".")
        return "\(name) \(version)"
    }

    /// Hover text: what each knob is and where an unset one comes from.
    public static func help(model: String?, effort: String?, agentFile: String?, engine: AgentEngine) -> String {
        let fallback = agentFile.map { "the \($0) agent file, else \(engine.label)'s default" } ?? "\(engine.label)'s default"
        let modelText = model.flatMap { $0.isEmpty ? nil : $0 }.map { "Model: \($0)" } ?? "Model: \(fallback)"
        let effortText = effort.flatMap { $0.isEmpty ? nil : $0 }.map { "Effort: \($0)" } ?? "Effort: \(fallback)"
        return modelText + "\n" + effortText
    }
}
