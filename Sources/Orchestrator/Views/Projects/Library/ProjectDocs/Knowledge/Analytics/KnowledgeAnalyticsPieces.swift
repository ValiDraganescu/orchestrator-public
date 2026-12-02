import OrchestratorUI
import SwiftUI

extension View {
    /// A content card of the Analytics page.
    func analyticsCard() -> some View {
        background(AppShellTokens.panelBackground, in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }
}

/// A problem in the warm colour: "never", "none", "no", "7 found nothing". With an action it is a button.
struct KnowledgeAnalyticsFlag: View {
    let text: String
    var help: String?
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .help(help ?? "")
        } else {
            label.help(help ?? "")
        }
    }

    private var label: some View {
        Text(text)
            .scaledFont(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(Color.orange.asText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
            .fixedSize()
    }
}

/// "Analytics" in the Knowledge side list, under Problems.
struct KnowledgeAnalyticsSideRow: View {
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: "chart.bar")
                    .scaledFont(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSelected ? AppShellTokens.selectedInk : AppShellTokens.secondaryInk)
                Text("Analytics")
                    .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("What agents search for, open and write in the knowledge base")
    }
}

/// A centred title and one sentence, in a card: no activity yet, or no recorder.
struct KnowledgeAnalyticsNotice: View {
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: AppShellTokens.paddingS) {
            Text(title)
                .scaledFont(.system(size: 15, weight: .semibold))
            Text(message)
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, 56)
        .frame(maxWidth: .infinity)
        .analyticsCard()
    }
}
