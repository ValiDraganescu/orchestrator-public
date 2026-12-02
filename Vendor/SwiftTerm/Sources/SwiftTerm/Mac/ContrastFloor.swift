// ORCHESTRATOR PATCH (whole file): a minimum contrast for text, like
// iTerm2's "Minimum contrast". Programs pick truecolor foregrounds for the
// ground they expect (Claude Code's dark theme paints light greys and
// pastels); on a light terminal those vanish. `TerminalView.minimumContrast`
// (1 = off) pushes a foreground that reads below the ratio against its cell's
// background toward black on a light ground, toward white on a dark one,
// keeping its hue, just far enough to reach it.
#if os(macOS)
import AppKit

extension NSColor {
    /// WCAG relative luminance (sRGB).
    var relativeLuminance: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 0 }
        func channel(_ v: CGFloat) -> CGFloat {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
    }

    static func contrastRatio(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This color, moved toward black or white just enough to read at
    /// `ratio` against `background`; unchanged when it already does.
    func ensuringContrast(_ ratio: CGFloat, against background: NSColor) -> NSColor {
        guard ratio > 1, let fg = usingColorSpace(.sRGB) else { return self }
        let bgL = background.relativeLuminance
        guard NSColor.contrastRatio(fg.relativeLuminance, bgL) < ratio else { return self }
        let target: NSColor = bgL > 0.4 ? .black : .white
        var low: CGFloat = 0, high: CGFloat = 1
        var best = fg.blended(withFraction: 1, of: target) ?? fg
        for _ in 0..<12 {
            let mid = (low + high) / 2
            guard let candidate = fg.blended(withFraction: mid, of: target) else { break }
            if NSColor.contrastRatio(candidate.relativeLuminance, bgL) >= ratio {
                best = candidate
                high = mid
            } else {
                low = mid
            }
        }
        return best
    }
}
#endif
