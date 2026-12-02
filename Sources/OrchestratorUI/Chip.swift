import SwiftUI

/// Visual style for a `Chip`.
public enum ChipStyle: Sendable {
    /// Capsule with a low-opacity fill in `color` and `color`-tinted
    /// text. The default for status pills, strength chips, tag chips.
    case filled
    /// Transparent fill, half-point stroke in `color`. For chips that
    /// should read as outlined badges.
    case outlined
    /// Full-saturation fill in `color`, white text. Reserved for
    /// system call-outs (e.g. "Shared with Orchestrator").
    case solid
}

/// Size preset for a `Chip`. Pick `.compact` for issue badges,
/// `.regular` for status pills, `.large` for headline chips.
public enum ChipSize: Sendable {
    case compact
    case regular
    case large

    var font: AppFont {
        switch self {
        case .compact: return .system(size: 9, weight: .semibold)
        case .regular: return .system(size: 10, weight: .semibold)
        case .large: return .system(size: 11, weight: .semibold)
        }
    }

    var hPadding: CGFloat {
        switch self {
        case .compact: return 5
        case .regular: return 6
        case .large: return 8
        }
    }

    var vPadding: CGFloat {
        switch self {
        case .compact: return 2
        case .regular: return 2
        case .large: return 3
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .compact: return 8
        case .regular: return 9
        case .large: return 10
        }
    }
}

/// One-shape chip used for tags, status pills, strength labels,
/// issue badges, and similar small tinted markers.
///
/// Examples:
/// ```
/// Chip(label: "Strong", color: .green)
/// Chip(label: "weak", color: .red, size: .compact)
/// Chip(label: "Shared with Orchestrator", color: .accentColor,
///      icon: "sparkle", style: .solid)
/// Chip(label: "from main", color: .secondary, style: .outlined)
/// ```
public struct Chip: View {
    let label: String
    let color: Color
    let icon: String?
    let style: ChipStyle
    let size: ChipSize

    public init(
        label: String,
        color: Color,
        icon: String? = nil,
        style: ChipStyle = .filled,
        size: ChipSize = .regular
    ) {
        self.label = label
        self.color = color
        self.icon = icon
        self.style = style
        self.size = size
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .scaledFont(.system(size: size.iconSize, weight: .semibold))
            }
            Text(label)
                .scaledFont(size.font)
                // One line, truncated: wrapped in a narrow column the
                // capsule turned into a tall oval.
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(textColor)
        .padding(.horizontal, size.hPadding)
        .padding(.vertical, size.vPadding)
        .background(background)
        .overlay(borderOverlay)
    }

    @ViewBuilder
    private var background: some View {
        switch style {
        case .filled:
            Capsule().fill(color.opacity(0.16))
        case .outlined:
            Capsule().fill(Color.clear)
        case .solid:
            Capsule().fill(color)
        }
    }

    @ViewBuilder
    private var borderOverlay: some View {
        if style == .outlined {
            Capsule().stroke(color, lineWidth: 0.5)
        }
    }

    private var textColor: Color {
        switch style {
        // Deepened in light mode: tinted text on a pale fill of its own
        // color read under 3:1 (`asText`).
        case .filled, .outlined: return color.asText
        case .solid: return .white
        }
    }
}
