import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// The translucent rounded panel every module sits in, with the small
/// uppercase title and hairline under it.
public struct WeatherCard<Content: View>: View {
    public var title: String?
    public var systemImage: String?
    @ViewBuilder public var content: Content

    public init(title: String? = nil, systemImage: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                WeatherCardTitle(title: title, systemImage: systemImage)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .weatherPanel()
    }
}

/// A square tile in the two-column grid: title, a big value, whatever
/// the tile draws, and a footer sentence pinned to the bottom.
public struct WeatherTile<Content: View>: View {
    public let title: String
    public let systemImage: String
    @ViewBuilder public var content: Content

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WeatherCardTitle(title: title, systemImage: systemImage)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .aspectRatio(1, contentMode: .fit)
        .weatherPanel()
    }
}

public struct WeatherCardTitle: View {
    public let title: String
    public var systemImage: String?

    public init(title: String, systemImage: String? = nil) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let systemImage { Image(systemName: systemImage) }
            Text(title)
        }
        .scaledFont(.subheadline.weight(.medium))
        .foregroundStyle(.white.opacity(0.85))
        .lineLimit(1)
    }
}

/// Big value line in a tile ("21°", "8 km").
public struct TileValue: View {
    public let text: String
    public var body: some View {
        Text(text).scaledFont(.system(size: 34, weight: .medium)).lineLimit(1).minimumScaleFactor(0.6)
    }
}

public struct TileFooter: View {
    public let text: String
    public var body: some View {
        Text(text).scaledFont(.footnote).lineLimit(3).fixedSize(horizontal: false, vertical: true)
    }
}

/// A capsule scale with a dot marking where a value sits (UV, AQI).
public struct ScaleBar: View {
    public let colors: [Color]
    public let fraction: Double

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                Circle()
                    .fill(.white)
                    .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1.5))
                    .frame(width: 8, height: 8)
                    .offset(x: max(0, min(geo.size.width - 8, geo.size.width * fraction - 4)))
            }
        }
        .frame(height: 5)
    }
}

extension View {
    /// Clear glass over the scene (iOS 26 Liquid Glass, the `.clear`
    /// variant): the painting shows through almost untouched, a dark tint
    /// in the scene's colour keeps white text readable over snow and bright skies, and a
    /// light edge, brighter where the light falls from the top left,
    /// draws the pane.
    public func weatherPanel(cornerRadius: CGFloat = 24) -> some View {
        modifier(WeatherPanel(cornerRadius: cornerRadius))
    }
}

/// See `weatherPanel()`. The tint is `weatherGlassTint`, the dark colour of
/// the page's scene (`SceneContext.glassTint`).
private struct WeatherPanel: ViewModifier {
    public let cornerRadius: CGFloat
    @Environment(\.weatherGlassTint) private var tint

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return content.glassEffect(.clear.tint(tint), in: shape)
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.12), .white.opacity(0.3)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing),
                                   lineWidth: 0.8)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
            .environment(\.colorScheme, .dark)
    }
}
