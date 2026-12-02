import SwiftUI
import OrchestratorCore

/// View → Fold Edit Diffs in Terminals (`TerminalDiffFolding`).
struct DiffFoldMenuToggle: View {
    @AppStorage(TerminalDiffFolding.key) private var fold = true

    var body: some View {
        Toggle("Fold Edit Diffs in Terminals", isOn: $fold)
            .onChange(of: fold) { _, _ in
                NotificationCenter.default.post(name: TerminalDiffFolding.changed, object: nil)
            }
    }
}
