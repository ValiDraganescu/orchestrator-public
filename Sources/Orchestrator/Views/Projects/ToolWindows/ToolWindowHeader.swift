import OrchestratorUI
import SwiftUI

/// The one title row every tool window panel starts with: its symbol and
/// title, a quiet line beside them, and the window's own controls at the end.
/// No close button: the ribbon icon collapses the panel.
struct ToolWindowHeader<Trailing: View>: View {
    let window: ToolWindow
    var subtitle: String = ""
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: window.symbol)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(window.title)
                    .scaledFont(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .scaledFont(.system(size: 11).monospacedDigit())
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: AppShellTokens.paddingS)
                trailing()
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .frame(height: 34)
            Divider()
        }
    }
}

extension ToolWindowHeader where Trailing == EmptyView {
    init(window: ToolWindow, subtitle: String = "") {
        self.init(window: window, subtitle: subtitle) { EmptyView() }
    }
}
