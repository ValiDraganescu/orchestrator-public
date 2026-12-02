import SwiftUI
import OrchestratorUI

/// Visual reference and live preview for `RunConfigToolbar`. Mirrors
/// the IntelliJ run-configuration selector that motivated the
/// component — the docs paragraph names what to look at; the live
/// preview lets you click through it.
struct RunConfigToolbarGallery: View {
    @State private var selection: String? = "dev"
    @State private var lastAction: String = "—"

    private let configs: [RunConfigToolbarItem<String>] = [
        RunConfigToolbarItem(
            id: "dev",
            name: "dev",
            icon: .badge(letter: "n", color: Color(red: 0.65, green: 0.20, blue: 0.20))
        ),
        RunConfigToolbarItem(
            id: "build",
            name: "build",
            icon: .badge(letter: "n", color: Color(red: 0.20, green: 0.45, blue: 0.70))
        ),
        RunConfigToolbarItem(
            id: "test",
            name: "test",
            icon: .symbol("checkmark.seal.fill")
        ),
        RunConfigToolbarItem(
            id: "current-file",
            name: "Current File",
            icon: .symbol("doc.text")
        )
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("RunConfigToolbar")
                    .font(.title2).bold()
                Text("IntelliJ-style run-configuration selector. A pill shows the active config; tapping it opens a rich-row dropdown where each row carries inline Run / Debug / overflow buttons. Designed to live inside a `ToolbarItem` on the macOS title bar.")
                    .font(.body)
                    .foregroundStyle(.secondary)

                Text("Live preview")
                    .font(.headline)
                previewPanel

                Text("Last action: \(lastAction)")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
        }
    }

    private var previewPanel: some View {
        HStack(spacing: 16) {
            RunConfigToolbar(
                items: configs,
                selection: $selection,
                staticEntries: [
                    RunConfigStaticEntry(label: "Edit Configurations\u{2026}") {
                        lastAction = "Edit Configurations\u{2026}"
                    }
                ],
                onRun: { id in lastAction = "run(\(id))" },
                onDebug: { id in lastAction = "debug(\(id))" },
                onOverflow: { id in lastAction = "overflow(\(id))" }
            )
            Spacer()
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                .fill(AppShellTokens.panelBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
        )
    }
}
