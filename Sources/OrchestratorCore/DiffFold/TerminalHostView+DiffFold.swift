import AppKit
import SwiftTerm

/// View → Fold Edit Diffs in Terminals: one switch for every terminal,
/// on by default.
public enum TerminalDiffFolding {
    public static let key = "terminal.foldEditDiffs"
    public static let changed = Notification.Name("TerminalDiffFoldingChanged")

    @MainActor
    public static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            guard newValue != isEnabled else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
}

extension TerminalHostView {
    /// Folds Claude Code's edit diffs (`ClaudeDiffFolder`) while the switch
    /// is on, and follows it.
    func installDiffFolding() {
        applyDiffFolding()
        diffFoldingObserver = NotificationCenter.default.addObserver(
            forName: TerminalDiffFolding.changed, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyDiffFolding() }
        }
    }

    private func applyDiffFolding() {
        let folder: TerminalRowFolder? = TerminalDiffFolding.isEnabled ? ClaudeDiffFolder.shared : nil
        guard getTerminal().rowFolder !== folder else { return }
        getTerminal().rowFolder = folder
        foldsChanged()
    }

    /// The find bar searches every row: folds open while it shows and
    /// close again after.
    func suspendDiffFolding(_ suspended: Bool) {
        guard getTerminal().rowFoldingSuspended != suspended else { return }
        getTerminal().rowFoldingSuspended = suspended
        foldsChanged()
    }
}
