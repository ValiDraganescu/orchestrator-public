import Foundation

/// Pure, deterministic transcript post-processing. Every stage here is a
/// plain string function with no I/O, no model, no timing — the pieces
/// the dictation pipeline can always rely on, and the pieces the
/// benchmark scores in isolation.
///
/// Pipeline order (see `TranscriptCleaner.clean`):
///   1. `stripDisfluencies` — drop standalone "uh"/"um" tokens.
///   2. `DictationVocabulary.applyReplacements` — user `heard => meant` rules.
///   3. (optional) on-device model rewrite, accepted only when
///      `isPlausibleRewrite` says the output is still the same utterance.
public enum DictationCleanup {
    /// Stages 1 + 2 together: what every transcript gets, model or not.
    public static func deterministic(_ text: String, vocabulary: DictationVocabulary.Snapshot) -> String {
        let stripped = stripDisfluencies(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return DictationVocabulary.applyReplacements(stripped, using: vocabulary)
    }

    /// Parakeet transcribes verbatim — every "uh"/"um" lands in the text.
    /// Dictation tools (superwhisper et al.) strip these before delivery;
    /// so do we. Only standalone filler tokens are removed, plus a comma
    /// that was attached to one ("today, uh, I" → "today, I").
    public static func stripDisfluencies(_ text: String) -> String {
        let fillers = ["uh", "um", "uhm", "umm", "erm", "er", "ah", "hmm", "mm"]
        let pattern = "(?i)(?<![\\w'])(?:" + fillers.joined(separator: "|") + ")[,.]?(?![\\w'])\\s*"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        // ", uh," wrapped in commas drops both commas ("umbrella, er, is" → "umbrella is").
        var out = text.replacingOccurrences(
            of: "(?i),\\s*(?:" + fillers.joined(separator: "|") + ")\\s*,", with: "", options: .regularExpression)
        out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "")
        // Collapse doubled spaces / space-before-punctuation left behind.
        out = out.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: "\\s+([,.!?;:])", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: ",\\s*,", with: ",", options: .regularExpression)
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        // Re-capitalize the first letter if we removed a leading filler.
        if let first = out.first, first.isLowercase {
            out = first.uppercased() + out.dropFirst()
        }
        return out
    }

    /// Deterministic guard for model chatter: drop markdown headings and
    /// "Transcript:"-style labels the model sometimes prepends despite the
    /// instructions, then unwrap a quote pair or code fence around the text.
    public static func stripDecoration(_ s: String) -> String {
        var lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Leading lines that are headings or bare labels are not transcript.
        let label = try! NSRegularExpression(pattern: #"^\s*(#+\s*)?(\**)?(corrected|cleaned|clean|final|edited|output)?\s*(transcript|transcription|text|result)\s*(\**)?:?\s*(\**)?\s*$"#, options: [.caseInsensitive])
        while let first = lines.first {
            let t = first.trimmingCharacters(in: .whitespaces)
            let isHeading = t.hasPrefix("#") && !t.hasPrefix("#!")
            let isLabel = label.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
            let isFence = t.hasPrefix("```")
            if t.isEmpty || isHeading || isLabel || isFence { lines.removeFirst() } else { break }
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty || last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        var out = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // An inline "Transcript: ..." prefix on the first line.
        if let r = out.range(of: #"^\**(corrected |cleaned |clean )?(transcript|transcription)\**:\**\s*"#, options: [.regularExpression, .caseInsensitive]) {
            out = String(out[r.upperBound...])
        }
        for (l, r) in [("\"", "\""), ("“", "”")] where out.count >= 2 && out.hasPrefix(l) && out.hasSuffix(r) {
            out = String(out.dropFirst().dropLast())
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Rewrite plausibility

    /// Why a model rewrite was rejected. `nil` from `rewriteRejection`
    /// means the rewrite is plausibly the same utterance.
    public enum Rejection: Equatable, CustomStringConvertible {
        case empty
        /// A refusal, an answer, or a "Sure, here's the corrected transcript:" preamble.
        case refusal
        case markdown
        case lengthRatio(Double)
        case droppedWords(retained: Double)
        case inventedWords(novel: Double)

        public var description: String {
            switch self {
            case .empty: return "empty output"
            case .refusal: return "model refused / replied instead of cleaning"
            case .markdown: return "introduced markdown"
            case .lengthRatio(let r): return "length ratio \(String(format: "%.2f", r)) out of range"
            case .droppedWords(let r): return "kept only \(Int(r * 100))% of the speaker's words"
            case .inventedWords(let r): return "\(Int(r * 100))% of the output words were never spoken"
            }
        }
    }

    /// Minimum share of the input's distinct words that must survive.
    /// Fillers and a couple of corrected homophones cost a few; a dropped
    /// sentence or a summary costs far more.
    public static let minimumRetention = 0.7
    /// Maximum share of output words that never appeared in the input. A
    /// homophone fix or a number rewrite adds one or two; an answer, a
    /// vocabulary leak, or a "Please fix the following…" tail adds many.
    public static let maximumNovelty = 0.3
    /// Character-length envelope around the input.
    public static let lengthRatioRange = 0.5..<1.6

    private static let refusalPattern = try! NSRegularExpression(
        pattern: #"^\s*(i\s*(cannot|can't|can not|am unable|'m unable|won't|will not)\b|(i'm |i am )?sorry\b|as an ai\b|unfortunately\b|(sure|certainly|of course|here's|here is)\b[^.\n]*\b(transcript|help|assist|clean)\b)"#,
        options: [.caseInsensitive])

    /// Decide whether `output` is still the utterance `input` describes.
    /// Deterministic content-word check — it catches the failure modes we
    /// have actually logged (refusals, answering the question, summarising,
    /// dropping a sentence, leaking the vocabulary prompt, appended
    /// instructions) but NOT a meaning flip that keeps the same words
    /// ("Animals should not be possible" → "No animals should be possible").
    public static func rewriteRejection(input: String, output: String) -> Rejection? {
        let out = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !out.isEmpty else { return .empty }
        if refusalPattern.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)) != nil {
            return .refusal
        }
        for marker in ["**", "`", "\n- ", "\n* ", "\n# "] where out.contains(marker) && !input.contains(marker) {
            return .markdown
        }
        let ratio = Double(out.count) / Double(max(1, input.count))
        guard lengthRatioRange.contains(ratio) else { return .lengthRatio(ratio) }
        let inWords = Set(words(input))
        let outWords = Set(words(out))
        guard !inWords.isEmpty, !outWords.isEmpty else { return .empty }
        // "seventeen thirty" → "17:30" legitimately drops the spelled-out
        // number words and gains numerals; neither counts against the
        // rewrite when the output actually contains a numeral.
        let gainedNumerals = outWords.contains(where: isNumeric) && !inWords.contains(where: isNumeric)
        let mustRetain = gainedNumerals ? inWords.subtracting(numberWords) : inWords
        if !mustRetain.isEmpty {
            let retained = Double(mustRetain.intersection(outWords).count) / Double(mustRetain.count)
            if retained < minimumRetention { return .droppedWords(retained: retained) }
        }
        let invented = outWords.subtracting(inWords).filter { !(gainedNumerals && isNumeric($0)) }
        let novel = Double(invented.count) / Double(outWords.count)
        if novel > maximumNovelty { return .inventedWords(novel: novel) }
        return nil
    }

    public static func isPlausibleRewrite(input: String, output: String) -> Bool {
        rewriteRejection(input: input, output: output) == nil
    }

    /// Spelled-out number vocabulary the model may legitimately turn into
    /// digits ("twenty percent" → "20%", "half past six" → "6:30").
    static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "hundred", "thousand", "million", "billion", "percent", "o'clock", "half", "quarter", "past", "to",
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "and", "a",
    ]

    static func isNumeric(_ w: String) -> Bool {
        w.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
    }

    /// Lower-cased word tokens (letters, digits, inner apostrophes).
    public static func words(_ s: String) -> [String] {
        let re = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:'[\p{L}]+)?"#)
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
            Range($0.range, in: s).map { s[$0].lowercased() }
        }
    }

    /// Word count as the pipeline sees it.
    public static func wordCount(_ s: String) -> Int { words(s).count }
}
