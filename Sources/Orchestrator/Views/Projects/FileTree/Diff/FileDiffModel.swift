import Foundation
import OrchestratorCore
import OrchestratorShared
import OrchestratorSyntax

/// The open file's changes against the last commit (`GitFileDiff`), for
/// the viewer's diff and the header's Changes toggle. git runs off the main
/// actor; a reload asked for while one runs is folded into one more after it.
@MainActor
final class FileDiffModel: ObservableObject {
    /// nil until loaded, and for a file with nothing to show (outside git,
    /// unchanged, binary).
    @Published private(set) var diff: FileDiff?
    /// `diff` laid out for `DiffView`.
    private(set) var layout: DiffLayout?
    @Published private(set) var loaded = false
    private(set) var path: String?
    /// Every unchanged line too ("Whole file", `DiffStyle.wholeFileKey`).
    var wholeFile = false {
        didSet { if wholeFile != oldValue { reload() } }
    }
    private var inFlight = false
    private var again = false

    /// Another file: forget the last one's diff and load this one's.
    func open(_ path: String) {
        guard path != self.path else { return }
        self.path = path
        diff = nil
        layout = nil
        loaded = false
        reload()
    }

    func reload() {
        guard let path else { return }
        if inFlight { again = true; return }
        inFlight = true
        let context = wholeFile ? FileDiff.wholeFileContext : 3
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = GitFileDiff.load(path: path, context: context)
            let diff: FileDiff? = switch result {
            case .diff(let text): UnifiedDiff.parse(text, path: path)
            case .untracked(let text): FileDiff.allAdded(text, path: path)
            case .unchanged, .notInRepo: nil
            }
            await self?.finish(path: path, diff: diff)
        }
    }

    private func finish(path: String, diff: FileDiff?) {
        inFlight = false
        if path == self.path {
            let shown = diff?.isEmpty == false ? diff : nil
            if shown != self.diff {
                layout = shown.map(DiffLayout.init(diff:))
                self.diff = shown
            }
            loaded = true
        }
        if again {
            again = false
            reload()
        }
    }
}
