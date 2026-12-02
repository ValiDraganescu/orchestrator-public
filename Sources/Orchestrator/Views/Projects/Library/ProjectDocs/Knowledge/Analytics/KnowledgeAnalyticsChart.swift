import OrchestratorUI
import SwiftUI

/// Opens (the accent) stacked on searches (grey), one bar per day. One `Canvas`, drawn once per
/// report: nothing animates. The day under the pointer is spelled out under the bars.
struct KnowledgeAnalyticsChart: View {
    let days: [KnowledgeAnalyticsSummary.Day]
    let peak: Int
    /// The day under the pointer.
    @State private var hovered: Int?

    private static let searchesColor = Color.primary.opacity(0.28)

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingL) {
                Text("Per day")
                    .scaledFont(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                legend("Opens", Color.accentColor)
                legend("Searches", Self.searchesColor)
            }
            bars
                .frame(height: 84)
            HStack(spacing: AppShellTokens.paddingM) {
                caption(days.first?.label ?? "")
                Spacer(minLength: 0)
                if let hovered, days.indices.contains(hovered) {
                    let day = days[hovered]
                    caption("\(day.label): \(day.opens) opens, \(day.searches) searches")
                    Spacer(minLength: 0)
                }
                caption("today")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, AppShellTokens.paddingL)
        .analyticsCard()
    }

    private var bars: some View {
        let days = self.days, peak = max(1, self.peak), lit = self.hovered
        return Canvas(rendersAsynchronously: false) { context, size in
            guard !days.isEmpty else { return }
            let slot = size.width / CGFloat(days.count)
            // A year of days leaves no room for gaps.
            let gap: CGFloat = slot >= 6 ? 2 : (slot >= 3 ? 1 : 0)
            for (index, day) in days.enumerated() where day.opens + day.searches > 0 {
                let x = CGFloat(index) * slot
                let width = max(1, slot - gap)
                let opens = size.height * CGFloat(day.opens) / CGFloat(peak)
                let searches = size.height * CGFloat(day.searches) / CGFloat(peak)
                let dim = lit != nil && lit != index
                if day.searches > 0 {
                    context.fill(Path(CGRect(x: x, y: size.height - opens - searches, width: width, height: searches)),
                                 with: .color(Self.searchesColor.opacity(dim ? 0.6 : 1)))
                }
                if day.opens > 0 {
                    context.fill(Path(CGRect(x: x, y: size.height - opens, width: width, height: opens)),
                                 with: .color(Color.accentColor.opacity(dim ? 0.6 : 1)))
                }
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1) }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                guard width > 0, !days.isEmpty else { return }
                let index = min(days.count - 1, max(0, Int(point.x / width * CGFloat(days.count))))
                if hovered != index { hovered = index }
            case .ended:
                if hovered != nil { hovered = nil }
            }
        }
        .accessibilityLabel("Opens and searches per day")
    }

    /// The bars' width, to find the day under the pointer.
    @State private var width: CGFloat = 0

    private func legend(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 8, height: 8)
            caption(text)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(AppShellTokens.secondaryInk)
            .lineLimit(1)
    }
}
