import SwiftUI

/// Base placeholder shape. A rounded rectangle filled with a subtle
/// tint above `AppShellTokens.panelBackground` so it reads as
/// "something is loading here" against the app's dark theme.
///
/// When `animated == true` a soft highlight band sweeps across on a
/// 1.4s linear loop — the classic shimmer effect. The animation is
/// suppressed automatically when the user has Reduce Motion enabled,
/// or when many skeletons stack and a caller opts out by passing
/// `animated: false` (animating dozens of shimmers at once is wasteful).
///
/// This is a leaf primitive. Compose it via `SkeletonLine`,
/// `SkeletonRow`, `SkeletonCard` rather than reaching for it
/// directly when those higher-level shapes fit.
public struct Skeleton: View {
    let width: CGFloat?
    let height: CGFloat
    let cornerRadius: CGFloat
    let animated: Bool

    public init(
        width: CGFloat? = nil,
        height: CGFloat = 12,
        cornerRadius: CGFloat = AppShellTokens.radiusSmall,
        animated: Bool = true
    ) {
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.animated = animated
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Self.baseTint)
            .frame(width: width, height: height)
            .modifier(ShimmerModifier(enabled: animated, cornerRadius: cornerRadius))
    }

    static let baseTint = Color.white.opacity(0.04)
}

/// Sweeping highlight band that masks itself to the underlying view.
/// Honors `accessibilityReduceMotion` — falls back to a static tint
/// when the user prefers reduced motion.
struct ShimmerModifier: ViewModifier {
    let enabled: Bool
    let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        if enabled && !reduceMotion {
            content
                .overlay(
                    GeometryReader { geo in
                        let bandWidth = max(geo.size.width * 0.6, 60)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: Color.white.opacity(0.08), location: 0.5),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: bandWidth)
                        .offset(x: phase * (geo.size.width + bandWidth) - bandWidth / 2)
                        .onAppear {
                            phase = -1
                            withAnimation(
                                .linear(duration: 1.4).repeatForever(autoreverses: false)
                            ) {
                                phase = 1
                            }
                        }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content
        }
    }
}

#Preview("Skeleton") {
    VStack(alignment: .leading, spacing: 8) {
        Skeleton(width: 80)
        Skeleton(width: 160, height: 16)
        Skeleton(width: 220, height: 12, cornerRadius: 6)
        Skeleton(width: 220, height: 12, animated: false)
    }
    .padding(16)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
