import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OrchestratorDatabases
import OrchestratorUI

/// Export ▾: the rows shown as CSV or JSON, to the clipboard or a file
/// (`NSSavePanel`, non-modal).
struct ExportMenu: View {
    let result: StatementResult?
    let baseName: String

    var body: some View {
        Menu {
            Section("Copy") {
                Button("CSV") { copy(.csv) }
                Button("JSON") { copy(.json) }
                Button("TSV") { copy(.tsv) }
            }
            Section("Save to a file") {
                Button("CSV…") { save(.csv) }
                Button("JSON…") { save(.json) }
            }
        } label: {
            Text("Export ▾").scaledFont(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(result == nil)
    }

    private func copy(_ format: ResultFormat) {
        guard let result else { return }
        DatabasesStyle.copy(format.render(columns: result.columns, rows: result.rows))
    }

    private func save(_ format: ResultFormat) {
        guard let result else { return }
        let text = format.render(columns: result.columns, rows: result.rows)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(baseName).\(format == .csv ? "csv" : "json")"
        panel.allowedContentTypes = [format == .csv ? .commaSeparatedText : .json]
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
