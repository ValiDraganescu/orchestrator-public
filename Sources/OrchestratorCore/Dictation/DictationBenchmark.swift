import Foundation

/// Input → expected-output benchmark for the dictation cleanup pipeline.
///
/// Cases live in `Tests/OrchestratorCoreTests/Fixtures/dictation-bench.json`
/// — real utterances pulled from the app log (the ones the model pass
/// mangled) plus synthetic filler / vocabulary / number cases. A case
/// passes when the pipeline's output, normalised, equals ANY of its
/// `accept` strings, so a case can allow both "leave it alone" and "fix
/// the homophone" without rewarding a rewrite that changes the words.
///
/// `DictationCleanupTests` scores the deterministic stages on every run;
/// `make dictation-bench` (`DICTATION_BENCH=1`) also scores the on-device
/// model and prints the scorecard.
public enum DictationBenchmark {
    public struct Case: Codable, Equatable {
        public var id: String
        public var input: String
        /// Acceptable outputs (compared after `normalize`).
        public var accept: [String]
        public var tags: [String]?
        public var note: String?

        public init(id: String, input: String, accept: [String], tags: [String]? = nil, note: String? = nil) {
            self.id = id
            self.input = input
            self.accept = accept
            self.tags = tags
            self.note = note
        }
    }

    public struct Row {
        public var caseID: String
        public var input: String
        public var output: String
        public var passed: Bool
        public var reason: String
        public var elapsed: TimeInterval
    }

    public struct Report {
        public var title: String
        public var rows: [Row]
        public var passed: Int { rows.filter(\.passed).count }
        public var passRate: Double { rows.isEmpty ? 0 : Double(passed) / Double(rows.count) }
        public var failures: [Row] { rows.filter { !$0.passed } }

        /// Markdown scorecard: summary line + one row per failure (and,
        /// when `verbose`, per pass) with the model's actual output so a
        /// reader can judge the miss without re-running anything.
        public func render(verbose: Bool = false) -> String {
            var out = ["## \(title): \(passed)/\(rows.count) passed (\(Int((passRate * 100).rounded()))%)", ""]
            let shown = verbose ? rows : failures
            if !shown.isEmpty {
                out.append("| result | case | input | output | note |")
                out.append("|---|---|---|---|---|")
                for r in shown {
                    out.append("| \(r.passed ? "pass" : "FAIL") | \(r.caseID) | \(cell(r.input)) | \(cell(r.output)) | \(cell(r.reason)) |")
                }
            }
            return out.joined(separator: "\n")
        }

        private func cell(_ s: String) -> String {
            s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ⏎ ")
        }
    }

    public static func loadCases(from data: Data) throws -> [Case] {
        try JSONDecoder().decode([Case].self, from: data)
    }

    /// Comparison key: lower-case, hyphens as spaces, punctuation other than
    /// apostrophes / `:` / `%` removed, whitespace collapsed. Punctuation and
    /// casing fixes are neither rewarded nor punished — the benchmark asks
    /// "are these still the speaker's words".
    public static func normalize(_ s: String) -> String {
        var t = s.lowercased().replacingOccurrences(of: "-", with: " ")
        t = t.replacingOccurrences(of: #"[^\p{L}\p{N}':%\s]"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    public static func matches(_ output: String, _ c: Case) -> Bool {
        let key = normalize(output)
        return c.accept.contains { normalize($0) == key }
    }

    /// Run every case through `stage` (output text + a short reason string).
    public static func run(
        _ cases: [Case],
        title: String,
        stage: (Case) async -> (output: String, reason: String)
    ) async -> Report {
        var rows: [Row] = []
        for c in cases {
            let started = Date()
            let (output, reason) = await stage(c)
            rows.append(Row(
                caseID: c.id,
                input: c.input,
                output: output,
                passed: matches(output, c),
                reason: reason,
                elapsed: Date().timeIntervalSince(started)))
        }
        return Report(title: title, rows: rows)
    }
}
