import SwiftUI

/// List-row placeholder shaped to drop into the same sidebar lists
/// that host `SidebarRow`, `RootRow`, `SessionRow`, `PRDRow`, etc.
///
/// Geometry mirrors `SidebarRow` — same horizontal padding, same
/// vertical padding, same outer `paddingS` gutter — so a list that
/// fades in real rows after loading does not visually jump.
///
/// - `showsLeadingDot` renders a small square placeholder where a
///   status dot or icon would sit on the real row.
/// - `lineCount` is 1 or 2; the second line is a `.short` placeholder
///   for cwd / subtitle copy.
public struct SkeletonRow: View {
    let showsLeadingDot: Bool
    let lineCount: Int
    let animated: Bool

    public init(
        showsLeadingDot: Bool = false,
        lineCount: Int = 1,
        animated: Bool = true
    ) {
        self.showsLeadingDot = showsLeadingDot
        self.lineCount = max(1, min(2, lineCount))
        self.animated = animated
    }

    public var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            if showsLeadingDot {
                Skeleton(width: 8, height: 8, cornerRadius: 4, animated: animated)
                    .frame(width: 14, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 4) {
                SkeletonLine(width: .long, height: 11, animated: animated)
                if lineCount > 1 {
                    SkeletonLine(width: .short, height: 9, animated: animated)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, AppShellTokens.paddingXS)
        .padding(.horizontal, AppShellTokens.paddingS)
    }
}

#Preview("SkeletonRow") {
    VStack(spacing: 0) {
        SkeletonRow(showsLeadingDot: true, lineCount: 1)
        SkeletonRow(showsLeadingDot: true, lineCount: 2)
        SkeletonRow(showsLeadingDot: false, lineCount: 1)
        SkeletonRow(showsLeadingDot: false, lineCount: 2)
    }
    .frame(width: 320)
    .background(AppShellTokens.sidebarBackground, in: Rectangle())
}
