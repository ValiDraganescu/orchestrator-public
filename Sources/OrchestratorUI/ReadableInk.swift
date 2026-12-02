import AppKit
import SwiftUI

// Text that reads on glass and on light grounds. The system's secondary and
// tertiary label colors are translucent greys that wash out on Liquid Glass
// in light mode, and a tinted label drawn on a pale fill of its own color
// (an orange "5" on light orange) falls under 3:1. These keep the hues and
// the hierarchy but hold a readable contrast, in light and dark.

public extension AppShellTokens {
    /// Secondary text, in place of `.secondary`: #4B4B57 in light, #B8BBC8
    /// in dark, as in the Liquid Glass mockups.
    static let secondaryInk = inkPair(light: 0x4B4B57, dark: 0xB8BBC8)
    /// A selected item's label on a lifted platter (the dock's current
    /// tab, an "All" filter that's on): #0060DF in light, #9CC8FF in dark,
    /// as in the mockups. The system accent read about 3:1 on the dark
    /// platter.
    static let selectedInk = inkPair(light: 0x0060DF, dark: 0x9CC8FF)
    /// Tertiary text, in place of `.tertiary`: section headers, hints.
    static let tertiaryInk = inkPair(light: 0x6B6B78, dark: 0x8E919E)

    private static func inkPair(light: Int, dark: Int) -> Color {
        let l = rgb(light), d = rgb(dark)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l
        })
    }

    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255,
                green: CGFloat((value >> 8) & 0xff) / 255,
                blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

public extension Color {
    /// This color used as text: in light appearance deepened toward black
    /// (hue kept) until it holds about 5:1 against white, so a tinted label
    /// on a pale fill of its own color reads; unchanged in dark.
    var asText: Color {
        let base = NSColor(self)
        return Color(nsColor: NSColor(name: nil) { appearance in
            var resolved = base
            appearance.performAsCurrentDrawingAppearance {
                resolved = base.usingColorSpace(.sRGB) ?? base
            }
            guard appearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua else { return resolved }
            return ReadableInk.deepened(resolved, toContrast: 5.0)
        })
    }
}

enum ReadableInk {
    static func luminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
    }

    /// Contrast against white.
    static func contrastOnWhite(_ color: NSColor) -> CGFloat {
        1.05 / (luminance(color) + 0.05)
    }

    /// `color` blended toward black just enough to reach `ratio` on white.
    static func deepened(_ color: NSColor, toContrast ratio: CGFloat) -> NSColor {
        guard contrastOnWhite(color) < ratio else { return color }
        var low: CGFloat = 0, high: CGFloat = 1
        var best = color.blended(withFraction: 1, of: .black) ?? color
        for _ in 0..<12 {
            let mid = (low + high) / 2
            guard let candidate = color.blended(withFraction: mid, of: .black) else { break }
            if contrastOnWhite(candidate) >= ratio { best = candidate; high = mid } else { low = mid }
        }
        return best.withAlphaComponent(color.alphaComponent)
    }
}
