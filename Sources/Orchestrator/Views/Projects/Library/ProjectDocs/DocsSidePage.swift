import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// A docs page (Features, Knowledge, Issues, Project tree) on the left of the content pane,
/// where an open file goes, so the selected terminal stays beside it on the right
/// (`ProjectNavigation.docsPage`). A thin header names the page and closes it; the open file,
/// if any, shows again.
struct DocsSidePage: View {
    let item: LibrarySelection
    let root: RootProject
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: Self.symbol(item))
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(Self.name(item))
                    .scaledFont(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                Text("Drag a row to a terminal")
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .lineLimit(1)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .scaledFont(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close \(Self.name(item))")
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingS)
            .background(AppShellTokens.dividerOverlay, in: Rectangle())
            LibraryDetailRouter(selection: item, root: root)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    static func name(_ item: LibrarySelection) -> String {
        switch item {
        case .features: return "Features"
        case .knowledge: return "Knowledge"
        case .issues: return "Issues"
        case .projectTree: return "Project tree"
        case .systemPrompt: return "System Prompt"
        case .security: return "Security"
        case .databases: return "Databases"
        }
    }

    private static func symbol(_ item: LibrarySelection) -> String {
        switch item {
        case .features: return "square.stack.3d.up"
        case .knowledge: return "book"
        case .issues: return "exclamationmark.circle"
        case .projectTree: return "list.bullet.indent"
        default: return "doc.text"
        }
    }
}
