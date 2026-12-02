import XCTest
@testable import OrchestratorCore

/// Deterministic dictation cleanup: filler strip, vocabulary rules, model
/// decoration strip, and the rewrite-plausibility guard. Runs on every
/// `swift test`. The model-backed scorecard lives in
/// `DictationBenchmarkTests` (env-gated).
final class DictationCleanupTests: XCTestCase {
    static let vocabulary = DictationVocabulary.Snapshot(
        replacements: [
            .init(heard: "any remainder", meant: "add a reminder"),
            .init(heard: "an advisor", meant: "NetVisor"),
        ],
        terms: ["Coolify", "NetVisor", "Bookings"])

    static func loadCases() throws -> [DictationBenchmark.Case] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "dictation-bench", withExtension: "json"))
        return try DictationBenchmark.loadCases(from: Data(contentsOf: url))
    }

    // MARK: - Deterministic stages score 100% on the benchmark

    func testDeterministicPipelinePassesEveryBenchmarkCase() async throws {
        let cases = try Self.loadCases()
        XCTAssertGreaterThan(cases.count, 20)
        let report = await DictationBenchmark.run(cases, title: "Deterministic cleanup") { c in
            (DictationCleanup.deterministic(c.input, vocabulary: Self.vocabulary), "deterministic")
        }
        print(report.render())
        XCTAssertEqual(report.failures.map(\.caseID), [], report.render())
    }

    /// `TranscriptCleaner.clean` with the model switched off is exactly the
    /// deterministic pipeline — the default live path.
    func testCleanWithoutModelIsDeterministic() async throws {
        for c in try Self.loadCases() {
            let out = await TranscriptCleaner.clean(c.input, vocabulary: Self.vocabulary, useModel: false)
            XCTAssertEqual(out, DictationCleanup.deterministic(c.input, vocabulary: Self.vocabulary), c.id)
        }
    }

    // MARK: - Fillers

    func testStripDisfluencies() {
        XCTAssertEqual(DictationCleanup.stripDisfluencies("Um so can you check"), "So can you check")
        XCTAssertEqual(DictationCleanup.stripDisfluencies("today, uh, I think"), "Today I think")
        XCTAssertEqual(DictationCleanup.stripDisfluencies("The umbrella, er, is here"), "The umbrella is here")
        // Not fillers: words that merely contain / neighbour the tokens.
        XCTAssertEqual(DictationCleanup.stripDisfluencies("Umbrellas erode ahead"), "Umbrellas erode ahead")
        XCTAssertEqual(DictationCleanup.stripDisfluencies("I'm here"), "I'm here")
    }

    // MARK: - Vocabulary file

    func testParseSkipsFencesHeadingsAndComments() {
        let file = """
        # Dictation vocabulary — words and phrases speech-to-text gets wrong.

        ```
        Two kinds of lines:
          heard phrase => what I meant     (exact, case-insensitive replacement)
          Some Term                        (a word/name I use; helps the AI cleanup)
        ```

        ## Orchestrator

        any remainder => add a reminder
        an advisor => NetVisor
        Coolify
        NetVisor
        Bookings
        """
        let snap = DictationVocabulary.parse(file)
        XCTAssertEqual(snap.replacements, Self.vocabulary.replacements)
        XCTAssertEqual(snap.terms, ["Coolify", "NetVisor", "Bookings"])
    }

    func testProjectVocabularyOutranksGlobal() {
        let global = DictationVocabulary.Snapshot(
            replacements: [.init(heard: "an advisor", meant: "an advisor"), .init(heard: "any remainder", meant: "add a reminder")],
            terms: ["Coolify"])
        let project = DictationVocabulary.Snapshot(
            replacements: [.init(heard: "An Advisor", meant: "NetVisor")],
            terms: ["NetVisor", "coolify"])
        let merged = DictationVocabulary.merge(global: global, project: project)
        XCTAssertEqual(merged.replacements.map(\.meant), ["NetVisor", "add a reminder"])
        XCTAssertEqual(merged.terms, ["NetVisor", "coolify"])
        XCTAssertEqual(DictationVocabulary.applyReplacements("ask an advisor", using: merged), "ask NetVisor")
        XCTAssertEqual(DictationVocabulary.applyReplacements("ask an advisor", using: global), "ask an advisor")
        XCTAssertTrue(DictationVocabulary.projectPath(projectRoot: "/tmp/p").hasSuffix("/tmp/p/.orchestrator/dictation-vocabulary.md"))
    }

    func testReplacementsAreWholeWordCaseInsensitiveLongestFirst() {
        let snap = DictationVocabulary.Snapshot(replacements: [
            .init(heard: "cool", meant: "COLD"),
            .init(heard: "cool if I", meant: "Coolify"),
        ])
        XCTAssertEqual(DictationVocabulary.applyReplacements("deploy to Cool If I now, cool", using: snap), "deploy to Coolify now, COLD")
        XCTAssertEqual(DictationVocabulary.applyReplacements("coolant", using: snap), "coolant")
    }

    // MARK: - Model output decoration

    func testStripDecoration() {
        XCTAssertEqual(DictationCleanup.stripDecoration("# Transcript\nHello there"), "Hello there")
        XCTAssertEqual(DictationCleanup.stripDecoration("**Corrected transcript:** Hello there"), "Hello there")
        XCTAssertEqual(DictationCleanup.stripDecoration("```\nHello there\n```"), "Hello there")
        XCTAssertEqual(DictationCleanup.stripDecoration("\"Hello there\""), "Hello there")
        XCTAssertEqual(DictationCleanup.stripDecoration("Hello there"), "Hello there")
    }

    // MARK: - Rewrite guard against the failures we actually logged

    func testGuardRejectsLoggedBadRewrites() {
        let bad: [(String, String, DictationCleanup.Rejection)] = [
            ("Do the recommended fix",
             "I cannot assist with that request.",
             .refusal),
            ("okay, let's do that",
             "Sure, I can help with that. Please provide the first transcript you'd like me to clean up.",
             .refusal),
            ("Okay, I understand. We need to remove the API to create shifts and to manage shifts. On our side, any new shift needs to be included and managed via migrations.",
             "Sure, here's the corrected transcript with the requested changes:\n\nOn our side, any new shift needs to be included and managed via migrations.",
             .refusal),
            ("And properly clean it up per your recommendations.",
             "Two kinds of lines:, Some Term, Coolify, NetVisor, Bookings",
             .droppedWords(retained: 0)),
            ("What I noticed is that it fails a lot for things like for short sentences. Things like okay, let's do that, or something similar with will go with the second option.",
             "okay, let's do that, or something similar with will go with the second option.",
             .lengthRatio(0)),
            ("You should probably stop the opus agents when the query tasks are done, and then we will start with a fable agent to add performance logging so we can better understand what's going on from a rendering point of view, and also I don't understand that blooming effect. I thought you are talking about the fertility area, if not, that kind of blooming should go away because it's just bad for my eyes.",
             "Stop opus agents when query tasks done, then start fable agent for performance logging. Better understand rendering point of view. Blooming effect confusing; thought fertility area. That kind of blooming should go away; bad for eyes.",
             .droppedWords(retained: 0)),
            ("When I open the picker, I want the combo box to be scrolled to the selected value.",
             "When I open the picker, I want the combo box to be scrolled to the selected value.\n\nPlease fix the following words:\n- heard phrase\n- any remainder",
             .markdown),
            ("We decided not to use channel grouping.",
             "We decided not to use **NetVisor** grouping.",
             .markdown),
            ("Okay, create a new task to help me figure this out later. We need to receive input from Latte about the shifts breakdown and we'll come back to this. Put the task in on hold and assign it to me, please.",
             "Create new task to receive input from Latte about shifts breakdown. Put task on hold. Assign task to user.",
             .droppedWords(retained: 0)),
            ("Text not visible in the brain details.",
             "Two kinds of lines:  \n Some Term (NetVisor) Coolify Bookings",
             .lengthRatio(0)),
        ]
        for (input, output, expected) in bad {
            let rejection = DictationCleanup.rewriteRejection(input: input, output: output)
            XCTAssertNotNil(rejection, "should reject: \(output)")
            // Compare the case, not the associated numbers.
            switch (rejection, expected) {
            case (.refusal?, .refusal), (.markdown?, .markdown), (.droppedWords?, .droppedWords),
                 (.inventedWords?, .inventedWords), (.lengthRatio?, .lengthRatio), (.empty?, .empty):
                break
            default:
                XCTFail("\(output): expected \(expected), got \(String(describing: rejection))")
            }
        }
    }

    func testGuardAcceptsGenuineCleanups() {
        let good: [(String, String)] = [
            ("Um so can you check the wether for tomorrow and uh add a reminder for six",
             "So can you check the weather for tomorrow and add a reminder for 6."),
            ("In staging they are already correctly attributed.",
             "In staging, they are already correctly attributed."),
            ("It always happen that the animals grow too much. Are they overfitted or something?",
             "It always happens that the animals grow too much. Are they overfitted or something?"),
            ("Set the alarm for seventeen thirty", "Set the alarm for 17:30."),
            ("We will delete the apis that manage the shifts currently.",
             "We will delete the APIs that manage the shifts currently."),
            ("okay, let's do that", "Okay, let's do that."),
        ]
        for (input, output) in good {
            XCTAssertNil(DictationCleanup.rewriteRejection(input: input, output: output), output)
        }
    }

    /// Documented blind spot: a meaning flip that keeps the same words gets
    /// through the guard. This is why the model pass is off by default.
    func testGuardCannotSeeMeaningFlips() {
        XCTAssertNil(DictationCleanup.rewriteRejection(
            input: "Animals should not be possible.", output: "No animals should be possible."))
    }

    func testBenchmarkNormalizationIgnoresPunctuationAndCase() {
        XCTAssertEqual(DictationBenchmark.normalize("Okay, let's do that."), DictationBenchmark.normalize("okay let's do that"))
        XCTAssertEqual(DictationBenchmark.normalize("wrap-around"), DictationBenchmark.normalize("wrap around"))
        XCTAssertNotEqual(DictationBenchmark.normalize("17:30"), DictationBenchmark.normalize("seventeen thirty"))
    }
}
