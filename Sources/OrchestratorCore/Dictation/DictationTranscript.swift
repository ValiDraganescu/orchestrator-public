import Foundation
import OrchestratorShared

/// One dictation session's words and spoken screenshots, in spoken order.
/// "Look at this, screenshot two, the console shows the error" collects as
/// prose → screenshot of monitor 2 → prose, and is delivered as
/// `Look at this /Users/me/Pictures/Orchestrator/Dictation/screenshot-…-monitor-2.png The console shows the error`.
///
/// Only the prose goes through cleanup (fillers, vocabulary, the optional
/// model pass), one run of consecutive prose at a time, so a path is never
/// rewritten. A screenshot is its plain absolute path: the shot folder has
/// no spaces, so the path reads as one link — a Claude prompt can open it,
/// a terminal ⌘-clicks it, any other app gets a path it can follow.
public struct DictationTranscript: Equatable {
    public enum Piece: Equatable {
        case prose(String)
        /// `label` names it in the live preview ("Monitor 2").
        case screenshot(path: String, label: String)
    }

    public private(set) var pieces: [Piece] = []

    public init() {}

    public var isEmpty: Bool { pieces.isEmpty }

    public var screenshotCount: Int {
        pieces.reduce(0) { n, piece in
            if case .screenshot = piece { return n + 1 }
            return n
        }
    }

    public mutating func append(prose text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { pieces.append(.prose(trimmed)) }
    }

    public mutating func append(screenshot path: String, label: String) {
        pieces.append(.screenshot(path: path, label: label))
    }

    /// What the HUD shows while the user is still talking.
    public var preview: String {
        pieces.map { piece in
            switch piece {
            case .prose(let text): return text
            case .screenshot(_, let label): return "[\(label) screenshot]"
            }
        }.joined(separator: " ")
    }

    /// The text to deliver: each run of prose cleaned by `clean`, each
    /// screenshot as its path, joined by spaces.
    public func composed(clean: (String) async -> String) async -> String {
        var out: [String] = []
        var run: [String] = []
        func flush() async {
            guard !run.isEmpty else { return }
            let cleaned = await clean(run.joined(separator: " "))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { out.append(cleaned) }
            run = []
        }
        for piece in pieces {
            switch piece {
            case .prose(let text):
                run.append(text)
            case .screenshot(let path, _):
                await flush()
                out.append(path)
            }
        }
        await flush()
        return out.joined(separator: " ")
    }

    // MARK: - Screenshot files

    /// `~/Pictures/<AppName>/Dictation` — user content, kept until the user
    /// deletes it (an agent may still be reading it). No spaces anywhere in
    /// the path, which is what lets it travel as plain text.
    public static func screenshotFolder() -> String {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        return pictures
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("Dictation", isDirectory: true)
            .path
    }

    /// `screenshot-2026-10-02-170512-monitor-2.png`, with `-2`, `-3`, …
    /// added while `taken` says the name is in use.
    public static func screenshotFileName(monitor: Int?, at date: Date, taken: (String) -> Bool) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = "screenshot-\(f.string(from: date))" + (monitor.map { "-monitor-\($0)" } ?? "")
        var name = base + ".png"
        var n = 2
        while taken(name) {
            name = "\(base)-\(n).png"
            n += 1
        }
        return name
    }
}
