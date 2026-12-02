import OrchestratorCodeIntel
import OrchestratorUI
import SwiftUI

/// What a worktree's code intelligence is doing, in a few words, for its
/// badge, the sidebar's footer and the details popover.
struct CodeIntelSummary {
    enum Tone { case idle, busy, ready, problem }

    let tone: Tone
    /// "Indexing 42%", "Indexed", "TypeScript starting", "Not indexed".
    let label: String
    /// "3,412 files · 41,203 symbols · TypeScript ready".
    let detail: String
    /// 0…1 while a count is known.
    let progress: Double?

    @MainActor
    init(_ workspace: CodeWorkspace) {
        let index = workspace.index
        var tone = Tone.ready
        var label = "Indexed"
        var progress: Double?
        switch index.phase {
        case .idle:
            tone = .idle
            label = "Not indexed"
        case .listing:
            tone = .busy
            label = "Listing files"
        case .indexing(let done, let total):
            tone = .busy
            progress = total > 0 ? Double(done) / Double(total) : nil
            label = total > 0 ? "Indexing \(Int((progress ?? 0) * 100))%" : "Indexing"
        case .ready:
            break
        case .failed:
            tone = .problem
            label = "Index failed"
        }
        var parts: [String] = []
        if index.fileCount > 0 {
            parts.append("\(index.fileCount.formatted()) files · \(index.symbolCount.formatted()) symbols")
        }
        for server in workspace.servers {
            let state = Self.describe(server)
            parts.append("\(server.name) \(state.text)")
            if tone == .ready || tone == .idle {
                switch state.tone {
                case .busy:
                    tone = .busy
                    label = "\(server.name) \(state.text)"
                    progress = server.work.first?.percentage.map { Double($0) / 100 }
                case .problem:
                    tone = .problem
                    label = "\(server.name) \(state.text)"
                default:
                    break
                }
            }
        }
        self.tone = tone
        self.label = label
        self.detail = parts.joined(separator: " · ")
        self.progress = progress
    }

    /// A server's state in a few words.
    @MainActor
    static func describe(_ server: LanguageServer) -> (text: String, tone: Tone) {
        switch server.state {
        case .idle: return ("waiting", .idle)
        case .installing: return ("installing", .busy)
        case .starting: return ("starting", .busy)
        case .ready:
            if let work = server.work.first {
                let percent = work.percentage.map { " \($0)%" } ?? ""
                return ((work.title.isEmpty ? "working" : work.title.lowercased()) + percent, .busy)
            }
            return ("ready", .ready)
        case .unavailable: return ("not installed", .problem)
        case .failed: return ("failed", .problem)
        case .stopped: return ("stopped", .idle)
        }
    }

    var color: Color {
        switch tone {
        case .idle: return AppShellTokens.tertiaryInk
        case .busy: return .accentColor
        case .ready: return AppShellTokens.successDot
        case .problem: return AppShellTokens.warningDot
        }
    }
}

/// A worktree's code intelligence in its picker row and on the picker
/// button: a spinner and the percentage while it indexes, a dot when ready,
/// a warning when a server can't run, a hollow dot before it was indexed.
struct CodeIntelBadge: View {
    @ObservedObject var workspace: CodeWorkspace

    var body: some View {
        let summary = CodeIntelSummary(workspace)
        HStack(spacing: 3) {
            switch summary.tone {
            case .busy:
                ProgressView().controlSize(.mini)
                if let progress = summary.progress {
                    Text("\(Int(progress * 100))%").monospacedDigit()
                }
            case .ready:
                Image(systemName: "circle.fill").scaledFont(.system(size: 5))
            case .idle:
                Image(systemName: "circle").scaledFont(.system(size: 5))
            case .problem:
                Image(systemName: "exclamationmark.triangle.fill")
            }
        }
        .scaledFont(.system(size: 9, weight: .semibold))
        .foregroundStyle(summary.color)
        .help(summary.detail.isEmpty ? "\(summary.label): indexes when you pick this checkout" : "\(summary.label) · \(summary.detail)")
    }
}
