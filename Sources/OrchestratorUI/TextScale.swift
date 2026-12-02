import SwiftUI

/// App-wide text scale (⇧⌘+ / ⇧⌘− / ⇧⌘0 in the View menu). macOS ignores
/// SwiftUI's Dynamic Type, and nearly every view sets a point size, so views
/// say `.scaledFont(...)` instead of `.font(...)` and the size is multiplied
/// by the environment's `textScale` at render time.
public enum TextScale {
    /// `UserDefaults` key the app's `@AppStorage` reads and the menu writes.
    public static let defaultsKey = "textScale"
    public static let range: ClosedRange<Double> = 0.8...1.8
    public static let step = 0.1

    public static func clamped(_ value: Double) -> Double {
        // Round to the step so repeated presses never drift (1.1 + 0.1 …).
        let rounded = (value / step).rounded() * step
        return min(max(rounded, range.lowerBound), range.upperBound)
    }
}

extension EnvironmentValues {
    @Entry public var textScale: CGFloat = 1
}

/// A font description that can be scaled: the subset of `Font` the app uses,
/// spelled the same way (`.system(size: 11, weight: .medium)`, `.caption`,
/// `.callout.monospaced()`), so call sites read like `.font(...)`.
public struct AppFont: Equatable, Sendable {
    public var size: CGFloat
    public var weight: Font.Weight?
    public var design: Font.Design?
    public var isMonospacedDigit = false
    public var isItalic = false

    public init(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) {
        self.size = size
        self.weight = weight
        self.design = design
    }

    public static func system(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> AppFont {
        AppFont(size: size, weight: weight, design: design)
    }

    public static func system(_ style: Font.TextStyle, design: Font.Design? = nil, weight: Font.Weight? = nil) -> AppFont {
        var font = AppFont.style(style)
        if let design { font.design = design }
        if let weight { font.weight = weight }
        return font
    }

    /// macOS text-style sizes (HIG, "macOS built-in text styles").
    static func style(_ style: Font.TextStyle) -> AppFont {
        switch style {
        case .largeTitle: return AppFont(size: 26)
        case .title: return AppFont(size: 22)
        case .title2: return AppFont(size: 17)
        case .title3: return AppFont(size: 15)
        case .headline: return AppFont(size: 13, weight: .bold)
        case .subheadline: return AppFont(size: 11)
        case .callout: return AppFont(size: 12)
        case .footnote: return AppFont(size: 10)
        case .caption: return AppFont(size: 10)
        case .caption2: return AppFont(size: 10, weight: .medium)
        default: return AppFont(size: 13)
        }
    }

    public static let largeTitle = style(.largeTitle)
    public static let title = style(.title)
    public static let title2 = style(.title2)
    public static let title3 = style(.title3)
    public static let headline = style(.headline)
    public static let subheadline = style(.subheadline)
    public static let body = style(.body)
    public static let callout = style(.callout)
    public static let footnote = style(.footnote)
    public static let caption = style(.caption)
    public static let caption2 = style(.caption2)

    public func weight(_ weight: Font.Weight) -> AppFont { var f = self; f.weight = weight; return f }
    public func bold() -> AppFont { weight(.bold) }
    public func monospaced() -> AppFont { var f = self; f.design = .monospaced; return f }
    public func monospacedDigit() -> AppFont { var f = self; f.isMonospacedDigit = true; return f }
    public func italic() -> AppFont { var f = self; f.isItalic = true; return f }

    public func font(scale: CGFloat) -> Font {
        var font = Font.system(size: size * scale, weight: weight ?? .regular, design: design ?? .default)
        if isMonospacedDigit { font = font.monospacedDigit() }
        if isItalic { font = font.italic() }
        return font
    }
}

private struct ScaledFont: ViewModifier {
    let font: AppFont?
    @Environment(\.textScale) private var scale

    func body(content: Content) -> some View {
        content.font(font?.font(scale: scale))
    }
}

extension View {
    /// `.font(...)` scaled by the app's text scale (`EnvironmentValues.textScale`).
    public func scaledFont(_ font: AppFont?) -> some View {
        modifier(ScaledFont(font: font))
    }

    /// Root of a window: publishes the scale and scales the default (body)
    /// font that controls and unstyled text fall back to.
    public func textScale(_ scale: CGFloat) -> some View {
        environment(\.textScale, scale)
            .font(AppFont.body.font(scale: scale))
    }
}
