import AppKit
import SwiftUI

/// Opens a docs file for editing: pass `openDocsFile` a file URL. `LibraryDetailRouter` sets it
/// to the app's file viewer (when the picked checkout holds the file); anywhere else the file is
/// revealed in Finder.
struct DocsFileOpener {
    let open: (URL) -> Void

    func callAsFunction(_ file: URL) { open(file) }

    static let finder = DocsFileOpener { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
}

extension EnvironmentValues {
    @Entry var openDocsFile = DocsFileOpener.finder
}

/// "Open in Editor" for one docs file, with Reveal in Finder and Copy Path behind a right click.
struct DocsOpenFileButton: View {
    let file: URL
    var title = "Open in Editor"
    @Environment(\.openDocsFile) private var openDocsFile

    var body: some View {
        Button { openDocsFile(file) } label: {
            Label(title, systemImage: "square.and.pencil")
                .scaledFont(.system(size: 11, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Open \(file.lastPathComponent) in the file viewer")
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
    }
}
