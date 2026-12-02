import Foundation

/// Tells a preview which source line the editor beside it shows at the top.
/// A plain reference, not observed state, so scrolling never re-renders the
/// viewer: the editor calls `send`, the preview listens.
@MainActor
final class PreviewScrollSync {
    /// The one preview following the editor (Markdown, CSV).
    var listener: ((Double) -> Void)?
    private(set) var line: Double = 1

    func send(_ line: Double) {
        self.line = line
        listener?(line)
    }
}
