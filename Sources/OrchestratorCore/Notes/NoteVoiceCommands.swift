import Foundation

/// Spoken commands inside a note-taking session. A finished utterance is
/// split into prose and commands in spoken order, so "Here's the broken
/// layout, screenshot two, and the console shows the error" becomes
/// text → screenshot of monitor 2 → text.
///
/// Grammar (case and punctuation ignored, "screen shot" = "screenshot"):
///   [take a | take | grab a | grab] screenshot [of | on | from | the |
///   monitor | screen | display | number]… <n>
/// where <n> is a digit 1–9 or a number word. Parakeet hears "two" as "to"
/// or "too" and "one" as "won", so those homophones count too — but only
/// when nothing follows them or a "monitor"/"screen"/"display"/"number"
/// word came first, because "I took a screenshot to show you" is prose.
/// A bare "screenshot" (no number) is a command only when it is the whole
/// utterance; it means the display under the mouse pointer.
/// "new paragraph" / "next paragraph" forces a paragraph break.
public enum NoteVoiceCommands {
    public enum Part: Equatable {
        case text(String)
        /// `monitor` nil = bare "screenshot": the display under the pointer.
        case screenshot(monitor: Int?)
        case paragraphBreak
    }

    /// Split one utterance into prose and commands.
    /// - Parameters:
    ///   - paragraphs: "new paragraph" is a command. Dictation passes
    ///     false: it only takes screenshot commands, the rest is prose.
    public static func parse(_ utterance: String, paragraphs: Bool = true) -> [Part] {
        let tokens = tokenize(utterance)
        var parts: [Part] = []
        var proseStart = utterance.startIndex
        var i = 0

        func flushProse(upTo end: String.Index) {
            guard proseStart < end else { return }
            let text = tidy(String(utterance[proseStart..<end]))
            if !text.isEmpty { parts.append(.text(text)) }
        }

        while i < tokens.count {
            if let match = matchCommand(tokens, at: i, paragraphs: paragraphs) {
                flushProse(upTo: tokens[match.first].range.lowerBound)
                parts.append(match.part)
                proseStart = tokens[match.last].range.upperBound
                i = match.last + 1
            } else {
                i += 1
            }
        }
        flushProse(upTo: utterance.endIndex)
        return capitalizeAfterCommands(parts)
    }

    /// A command spotted in a live transcript: the monitor, and the index
    /// of the word that named it (the capture's identity while later
    /// partials revise the text around it).
    public struct LiveCommand: Equatable {
        public let monitor: Int
        public let word: Int
    }

    /// The commands a live transcript may hold so far, in order — what the
    /// session captures early, before the utterance is final.
    ///
    /// Deliberately looser than `parse`: the streaming model mishears the
    /// command ("in the shot one", "screenshot though", "screot two",
    /// "screenshot too") while the final pass gets it right. A wrong guess
    /// only costs a capture the final transcript doesn't confirm (deleted);
    /// a missed one takes the picture seconds late, when the utterance ends.
    /// So any "scre…" word (not "screen"/"screens") or "shot" opens a
    /// command, and a homophone at the end of the text counts.
    public static func screenshotCommands(inPartial text: String) -> [LiveCommand] {
        let tokens = tokenize(text)
        var commands: [LiveCommand] = []
        var i = 0
        while i < tokens.count {
            guard isLooseScreenshotWord(tokens[i].word) else {
                i += 1
                continue
            }
            var j = i + 1
            var sawTarget = false
            var skipped = 0
            while j < tokens.count, connectorWords.contains(tokens[j].word), skipped < 3 {
                if targetWords.contains(tokens[j].word) { sawTarget = true }
                j += 1
                skipped += 1
            }
            if j < tokens.count, let n = looseNumber(tokens[j].word, isLast: j == tokens.count - 1, sawTarget: sawTarget) {
                commands.append(LiveCommand(monitor: n, word: j))
                i = j + 1
            } else {
                i += 1
            }
        }
        return commands
    }

    private static func isLooseScreenshotWord(_ word: String) -> Bool {
        if screenshotWords.contains(word) || word == "shot" || word == "shots" { return true }
        return word.hasPrefix("scre") && word != "screen" && word != "screens"
    }

    /// Streaming-only mishearings of "two".
    private static let liveHomophones: [String: Int] = ["though": 2, "tho": 2]

    private static func looseNumber(_ word: String, isLast: Bool, sawTarget: Bool) -> Int? {
        if let n = number(word, isLast: isLast, sawTarget: sawTarget) { return n }
        if let n = liveHomophones[word], sawTarget || isLast { return n }
        return nil
    }

    // MARK: - Tokens

    struct Token {
        /// Lowercased word, "screen shot" merged into "screenshot".
        let word: String
        let range: Range<String.Index>
    }

    static func tokenize(_ text: String) -> [Token] {
        guard let re = try? NSRegularExpression(pattern: #"[\p{L}\p{N}']+"#) else { return [] }
        var raw: [Token] = []
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            raw.append(Token(word: text[r].lowercased().replacingOccurrences(of: "'", with: ""), range: r))
        }
        var merged: [Token] = []
        var i = 0
        while i < raw.count {
            if raw[i].word == "screen", i + 1 < raw.count, ["shot", "shots"].contains(raw[i + 1].word) {
                merged.append(Token(word: "screenshot", range: raw[i].range.lowerBound..<raw[i + 1].range.upperBound))
                i += 2
            } else {
                merged.append(raw[i])
                i += 1
            }
        }
        return merged
    }

    // MARK: - Matching

    private struct Match {
        let first: Int
        let last: Int
        let part: Part
    }

    private static let screenshotWords: Set<String> = ["screenshot", "screenshots"]
    private static let connectorWords: Set<String> = ["of", "on", "from", "the", "monitor", "screen", "display", "number"]
    /// Connectors that make the following number unambiguous.
    private static let targetWords: Set<String> = ["monitor", "screen", "display", "number"]
    private static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9,
    ]
    private static let homophones: [String: Int] = ["won": 1, "to": 2, "too": 2, "for": 4]
    private static let bareTrailers: Set<String> = ["please", "now"]

    private static func matchCommand(_ tokens: [Token], at i: Int, paragraphs: Bool) -> Match? {
        let word = tokens[i].word
        if paragraphs, word == "new" || word == "next", i + 1 < tokens.count, tokens[i + 1].word == "paragraph" {
            return Match(first: i, last: i + 1, part: .paragraphBreak)
        }
        guard screenshotWords.contains(word) else { return nil }
        let first = takePrefixStart(tokens, before: i)

        var j = i + 1
        var sawTarget = false
        var skipped = 0
        while j < tokens.count, connectorWords.contains(tokens[j].word), skipped < 3 {
            if targetWords.contains(tokens[j].word) { sawTarget = true }
            j += 1
            skipped += 1
        }
        if j < tokens.count, let n = number(tokens[j].word, isLast: j == tokens.count - 1, sawTarget: sawTarget) {
            return Match(first: first, last: j, part: .screenshot(monitor: n))
        }

        // Bare "screenshot": only as the whole utterance.
        guard first == 0 else { return nil }
        var k = i + 1
        while k < tokens.count, bareTrailers.contains(tokens[k].word) { k += 1 }
        guard k == tokens.count else { return nil }
        return Match(first: first, last: tokens.count - 1, part: .screenshot(monitor: nil))
    }

    private static func number(_ word: String, isLast: Bool, sawTarget: Bool) -> Int? {
        if let n = Int(word) { return (1...9).contains(n) ? n : nil }
        if let n = numberWords[word] { return n }
        if let n = homophones[word], sawTarget || isLast { return n }
        return nil
    }

    /// "take a screenshot" / "grab screenshot": swallow the verb with the command.
    private static func takePrefixStart(_ tokens: [Token], before i: Int) -> Int {
        let verbs: Set<String> = ["take", "grab", "capture"]
        if i >= 2, verbs.contains(tokens[i - 2].word), ["a", "another"].contains(tokens[i - 1].word) { return i - 2 }
        if i >= 1, verbs.contains(tokens[i - 1].word) { return i - 1 }
        return i
    }

    // MARK: - Prose

    /// Trim the seams a removed command leaves: whitespace, a dangling
    /// comma or dash before it, the period it ended with after it.
    static func tidy(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading = CharacterSet(charactersIn: ",.;:!?—–-").union(.whitespaces)
        let trailing = CharacterSet(charactersIn: ",;:—–-").union(.whitespaces)
        while let c = s.unicodeScalars.first, leading.contains(c) { s.unicodeScalars.removeFirst() }
        while let c = s.unicodeScalars.last, trailing.contains(c) { s.unicodeScalars.removeLast() }
        return s
    }

    /// Prose that followed a command starts a new sentence.
    private static func capitalizeAfterCommands(_ parts: [Part]) -> [Part] {
        var out = parts
        for idx in out.indices where idx > 0 {
            guard case .text(let t) = out[idx], let first = t.first, first.isLowercase else { continue }
            switch out[idx - 1] {
            case .text: continue
            default: out[idx] = .text(first.uppercased() + t.dropFirst())
            }
        }
        return out
    }
}
