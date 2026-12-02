import SwiftUI

/// Dashboard stat tile: a tinted icon block on the left, a value
/// stacked above a label on the right. Sits on the standard panel
/// background with the standard card stroke.
public struct StatCard: View {
    let label: String
    let value: String
    let icon: String
    let color: Color

    public init(label: String, value: String, icon: String, color: Color) {
        self.label = label
        self.value = value
        self.icon = icon
        self.color = color
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .scaledFont(.system(size: 18))
                .foregroundStyle(color)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall + 2)
                        .fill(color.opacity(0.15))
                )
            VStack(alignment: .leading, spacing: 1) {
                Text(value).scaledFont(.title3).bold()
                Text(label)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer()
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .fill(AppShellTokens.panelBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth)
        )
    }
}
