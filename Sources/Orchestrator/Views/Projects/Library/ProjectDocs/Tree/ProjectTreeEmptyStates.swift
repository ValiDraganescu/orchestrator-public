import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The profile names no `tree` module: what the page is, and how to give the project one.
struct ProjectTreeNoModule: View {
    /// `<docs>/project.md`.
    let profile: URL
    let isLoading: Bool
    let reload: () -> Void
    @Environment(\.openDocsFile) private var openDocsFile

    var body: some View {
        ProjectTreeCard(icon: "list.bullet.indent", title: "This project has no Project tree yet") {
            Text("The Project tree lists every page of the project by entry point, read from the code each time, and shows which features' docs mention each page. The pages come from a small Node module that the project's profile names.")
                .fixedSize(horizontal: false, vertical: true)
            ProjectTreeSnippet(title: "1. Name the module in the front matter of project.md", code: """
            ---
            tree: scripts/project-routes.mjs
            ---
            """)
            ProjectTreeSnippet(title: "2. Write the module: one tree per entry point", code: """
            export default async function entries({ root, tree }) {
              // root: the main checkout. Read the routes from the code here.
              return [
                tree("App", "app.example.com", [
                  { path: "/", file: "src/app/page.tsx" },
                  { path: "/sites/[id]", file: "src/app/sites/[id]/page.tsx" },
                ]),
              ];
            }
            """)
            Text("The path is relative to the main checkout. The page appears in the Library once the profile names a module.")
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AppShellTokens.paddingL) {
                Button("Open project.md") { openDocsFile(profile) }
                    .buttonStyle(.borderedProminent)
                ProjectTreeReloadButton(isLoading: isLoading, title: "Check Again", reload: reload)
            }
        }
    }
}

/// The tree could not be read: what failed, in the module's own words, and Reload.
struct ProjectTreeFailure: View {
    let error: ProjectTreeError
    /// The module file, when the error is about its code.
    let module: URL?
    let isLoading: Bool
    let reload: () -> Void
    @Environment(\.openDocsFile) private var openDocsFile

    private var icon: String {
        switch error {
        case .nodeMissing, .launchFailed: return "shippingbox"
        case .moduleMissing: return "questionmark.folder"
        case .timedOut: return "clock.badge.exclamationmark"
        case .moduleFailed, .badOutput: return "exclamationmark.triangle"
        }
    }

    var body: some View {
        ProjectTreeCard(icon: icon, title: error.title) {
            HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(AppShellTokens.warningDot)
                VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                    Text(error.errorDescription ?? "")
                        .scaledFont(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !error.detail.isEmpty {
                        Text(error.detail)
                            .scaledFont(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(AppShellTokens.paddingXL)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppShellTokens.warningDot.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
            HStack(spacing: AppShellTokens.paddingL) {
                ProjectTreeReloadButton(isLoading: isLoading, title: "Reload", reload: reload)
                    .buttonStyle(.borderedProminent)
                if let module {
                    Button("Open \(module.lastPathComponent)") { openDocsFile(module) }
                }
            }
        }
    }
}

/// A readable column with an icon and a title, for the page's empty states.
private struct ProjectTreeCard<Content: View>: View {
    let icon: String
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXL) {
                Image(systemName: icon)
                    .scaledFont(.system(size: 30, weight: .light))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                Text(title)
                    .scaledFont(.system(size: 18, weight: .semibold))
                content()
                    .scaledFont(.system(size: 13))
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(AppShellTokens.paddingXXL * 2)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct ProjectTreeSnippet: View {
    let title: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Text(title)
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text(code)
                .scaledFont(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(AppShellTokens.paddingXL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
    }
}
