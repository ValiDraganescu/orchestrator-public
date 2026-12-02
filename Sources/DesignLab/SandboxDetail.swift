import SwiftUI
import OrchestratorUI

/// Sandbox tab's detail pane — routes the active component-gallery
/// section to its page. (Previously the Gallery tab; that tab was
/// renamed to Projects and moved to a realistic project mockup.)
struct SandboxDetail: View {
    @EnvironmentObject private var state: DesignLabState

    var body: some View {
        Group {
            switch state.section {
            case .layout: LayoutGallery()
            case .runConfig: RunConfigToolbarGallery()
            case .buttons: ButtonsGallery()
            case .typography: TypographyGallery()
            case .colors: ColorsGallery()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppShellTokens.contentBackground, in: Rectangle())
    }
}

/// Info pane shown below the sandbox content. Surfaces the current
/// section name + a short description so the bottom-pane slot is
/// always populated while we iterate.
struct SandboxInfoPane: View {
    @EnvironmentObject private var state: DesignLabState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.section.label)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(description(for: state.section))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(AppShellTokens.paddingL)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private func description(for section: DesignSection) -> String {
        switch section {
        case .layout: return "AppShellLayout — top bar, sidebar, content, info pane, bottom tabs."
        case .runConfig: return "RunConfigToolbar — IntelliJ-style run-config selector + run/debug buttons for the macOS title bar."
        case .buttons: return "Button variants. Empty for now."
        case .typography: return "Font scales and text styles. Empty for now."
        case .colors: return "Palette swatches. Empty for now."
        }
    }
}
