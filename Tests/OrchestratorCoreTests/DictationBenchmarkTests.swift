import XCTest
@testable import OrchestratorCore

/// Scores the on-device Foundation Model pass against the shared fixture.
/// Slow, needs macOS 26 with Apple Intelligence available, and the model
/// is non-deterministic — so it only runs under `DICTATION_BENCH=1`
/// (`make dictation-bench`). Prints two scorecards:
///
///   * "Model, guarded" — what live dictation would deliver with the model
///     pass switched ON (rewrite accepted only when the plausibility guard
///     agrees; otherwise the deterministic text).
///   * "Model, raw" — what the model itself produced, so a reader sees how
///     much of the guarded score is the guard saving us.
///
/// Fails when the guarded pass rate is below `DICTATION_BENCH_MIN`
/// (default 90%) — the bar for flipping the pass on by default.
final class DictationBenchmarkTests: XCTestCase {
    func testModelCleanupScorecard() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["DICTATION_BENCH"] == "1", "set DICTATION_BENCH=1 (make dictation-bench) to score the on-device model")
        try XCTSkipUnless(TranscriptCleaner.isAvailable, "Apple on-device model unavailable on this Mac")
        let minimum = Double(env["DICTATION_BENCH_MIN"] ?? "") ?? 0.9
        let cases = try DictationCleanupTests.loadCases()
        let vocabulary = DictationCleanupTests.vocabulary

        var rawOutputs: [String: (String, String)] = [:]
        let guarded = await DictationBenchmark.run(cases, title: "Model, guarded (what dictation would deliver)") { c in
            let det = DictationCleanup.deterministic(c.input, vocabulary: vocabulary)
            let pass = await TranscriptCleaner.modelPass(det, vocabulary: vocabulary)
            rawOutputs[c.id] = (pass.modelOutput ?? det, pass.reason)
            let note = "\(pass.reason) (\(String(format: "%.2f", pass.elapsed))s)"
            return (pass.accepted ?? det, note)
        }
        let raw = await DictationBenchmark.run(cases, title: "Model, raw (unguarded output)") { c in
            rawOutputs[c.id] ?? ("", "no run")
        }

        let card = [guarded.render(verbose: true), "", raw.render()].joined(separator: "\n")
        print("\n" + card + "\n")
        try card.write(toFile: NSTemporaryDirectory() + "dictation-bench.md", atomically: true, encoding: .utf8)
        print("scorecard written to \(NSTemporaryDirectory())dictation-bench.md")

        XCTAssertGreaterThanOrEqual(
            guarded.passRate, minimum,
            "guarded model pass rate \(Int(guarded.passRate * 100))% is under the \(Int(minimum * 100))% bar")
    }
}
