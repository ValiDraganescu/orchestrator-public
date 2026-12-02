import SwiftUI

/// Width preset for a `SkeletonLine`. Maps to a fixed point-width so
/// stacks of lines look organic rather than uniform — mimicking the
/// way real text varies in length.
///
/// - `.short`  → 80pt   (timestamps, short labels)
/// - `.medium` → 140pt  (default — body text width)
/// - `.long`   → 220pt  (titles, longer rows)
/// - `.full`   → expand to fill available width
/// - `.fixed`  → explicit width
public enum SkeletonLineWidth {
    case short
    case medium
    case long
    case full
    case fixed(CGFloat)
}

/// Single-line text placeholder. Sits in for a `Text` while content
/// is being fetched. Pair a `.long` line with a `.short` line below
/// to evoke a title + subtitle pattern.
public struct SkeletonLine: View {
    let width: SkeletonLineWidth
    let height: CGFloat
    let animated: Bool

    public init(
        width: SkeletonLineWidth = .medium,
        height: CGFloat = 12,
        animated: Bool = true
    ) {
        self.width = width
        self.height = height
        self.animated = animated
    }

    public var body: some View {
        switch width {
        case .full:
            Skeleton(width: nil, height: height, animated: animated)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .short:
            Skeleton(width: 80, height: height, animated: animated)
        case .medium:
            Skeleton(width: 140, height: height, animated: animated)
        case .long:
            Skeleton(width: 220, height: height, animated: animated)
        case .fixed(let w):
            Skeleton(width: w, height: height, animated: animated)
        }
    }
}

#Preview("SkeletonLine") {
    VStack(alignment: .leading, spacing: 8) {
        SkeletonLine(width: .short)
        SkeletonLine(width: .medium)
        SkeletonLine(width: .long, height: 16)
        SkeletonLine(width: .full)
        SkeletonLine(width: .fixed(60), height: 10)
    }
    .padding(16)
    .frame(width: 320)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
