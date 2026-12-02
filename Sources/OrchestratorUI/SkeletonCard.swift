import SwiftUI

/// Card-shaped placeholder for the right-hand detail pane while a
/// project's data is being read. Sits on the same panel background +
/// stroke as `Card`, with `lineCount` lines stacked inside.
///
/// Pass an explicit `height` for header rows / hero strips that need
/// to lock in their final size before content arrives (prevents the
/// layout from re-flowing when the real content lands). Omit it for
/// blocks that should size naturally to their line count.
public struct SkeletonCard: View {
    let lineCount: Int
    let height: CGFloat?
    let animated: Bool

    public init(
        lineCount: Int = 3,
        height: CGFloat? = nil,
        animated: Bool = true
    ) {
        self.lineCount = max(1, lineCount)
        self.height = height
        self.animated = animated
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            ForEach(0..<lineCount, id: \.self) { index in
                SkeletonLine(width: widthFor(index), height: 12, animated: animated)
            }
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard)
                .fill(AppShellTokens.panelBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard)
                .stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth)
        )
    }

    private func widthFor(_ index: Int) -> SkeletonLineWidth {
        if index == 0 { return .long }
        if index == lineCount - 1 && lineCount > 1 { return .medium }
        return .full
    }
}

#Preview("SkeletonCard") {
    VStack(spacing: 12) {
        SkeletonCard(lineCount: 1, height: 44)
        SkeletonCard(lineCount: 3)
        SkeletonCard(lineCount: 5)
    }
    .padding(16)
    .frame(width: 420)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
