import FluidAudio
import Foundation

/// One utterance in spoken order: prose, and the screenshots taken with
/// ⇧⌥<n> while it was being said.
public enum UtteranceChunk: Equatable {
    case text(String)
    /// `id` is the key press's mark (`KeyedScreenshotMarks.press`).
    case keyedScreenshot(id: Int)
}

/// Screenshots taken with ⇧⌥1…⇧⌥9 (⇧⌥0: the display under the pointer)
/// during a voice session. The capture fires on the key press; where it
/// lands in the text is only known once the utterance's batch pass returns,
/// so each press is marked with how far into the utterance's audio it came,
/// and `chunks` places it after the last word whose middle was spoken
/// before the press.
public struct KeyedScreenshotMarks {
    public struct Mark: Equatable {
        public let id: Int
        /// Samples into the utterance's audio.
        public let sample: Int

        public init(id: Int, sample: Int) {
            self.id = id
            self.sample = sample
        }
    }

    private var nextID = 0
    /// Marks of the utterance in progress.
    public private(set) var pending: [Mark] = []

    public init() {}

    /// A key press `sample` samples into the utterance in progress; the
    /// mark's id.
    public mutating func press(atSample sample: Int) -> Int {
        let id = nextID
        nextID += 1
        pending.append(Mark(id: id, sample: sample))
        return id
    }

    /// `count` samples were dropped from the front of the utterance in
    /// progress (idle-silence trim).
    public mutating func trimmed(_ count: Int) {
        pending = pending.map { Mark(id: $0.id, sample: max(0, $0.sample - count)) }
    }

    /// The utterance in progress was cut: its marks.
    public mutating func take() -> [Mark] {
        defer { pending = [] }
        return pending
    }

    /// The utterance as prose and screenshots in spoken order.
    /// - Parameters:
    ///   - text: the utterance's transcript.
    ///   - words: its word timings (seconds into the audio); when there are
    ///     none (streamed fallback) the words are spread evenly over
    ///     `duration`.
    public static func chunks(text: String, words: [WordTiming], marks: [Mark],
                              duration: TimeInterval, sampleRate: Double = 16_000) -> [UtteranceChunk] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !marks.isEmpty else { return text.isEmpty ? [] : [.text(text)] }

        let split = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let tokens: [String]
        let middles: [TimeInterval]
        if words.isEmpty {
            tokens = split
            middles = split.indices.map { (Double($0) + 0.5) / Double(split.count) * duration }
        } else {
            // The transcript keeps the batch pass's spelling; its words line
            // up with the timings one to one unless the decoder disagreed.
            tokens = words.count == split.count ? split : words.map(\.word)
            middles = words.map { ($0.startTime + $0.endTime) / 2 }
        }

        var out: [UtteranceChunk] = []
        var start = 0
        func flush(upTo end: Int) {
            guard end > start else { return }
            var prose = NoteVoiceCommands.tidy(tokens[start..<end].joined(separator: " "))
            // Prose after a screenshot starts a new sentence, as after a
            // spoken command.
            if case .keyedScreenshot = out.last, let first = prose.first, first.isLowercase {
                prose = first.uppercased() + prose.dropFirst()
            }
            if !prose.isEmpty { out.append(.text(prose)) }
            start = end
        }
        for mark in marks.sorted(by: { ($0.sample, $0.id) < ($1.sample, $1.id) }) {
            let at = Double(mark.sample) / sampleRate
            var end = start
            while end < tokens.count, middles[end] <= at { end += 1 }
            flush(upTo: end)
            out.append(.keyedScreenshot(id: mark.id))
        }
        flush(upTo: tokens.count)
        return out
    }
}
