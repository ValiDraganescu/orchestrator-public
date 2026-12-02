import AppKit
import SwiftTerm

/// The terminal's colors in light and dark appearance. The window follows
/// the system appearance, so the terminal sheet does too: a light sheet
/// with dark text in light mode, the One Dark ground in dark mode.
/// `TerminalHostView.applyPalette()` installs the set for its effective
/// appearance and re-installs it when the appearance changes; SwiftUI
/// surfaces around a terminal paint `background` (a dynamic color).
public enum TerminalPalette {
    /// Behind the terminal's text, and the sheet it sits on.
    public static let background = NSColor(name: "OrchestratorTerminalBackground") { appearance in
        isDark(appearance) ? darkBackground : lightBackground
    }

    public static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    static let darkBackground = NSColor(srgbRed: 0x28 / 255.0, green: 0x2c / 255.0, blue: 0x34 / 255.0, alpha: 1)
    static let darkForeground = NSColor(srgbRed: 0xcc / 255.0, green: 0xcc / 255.0, blue: 0xcc / 255.0, alpha: 1)
    static let lightBackground = NSColor(srgbRed: 0xfb / 255.0, green: 0xfb / 255.0, blue: 0xfc / 255.0, alpha: 1)
    static let lightForeground = NSColor(srgbRed: 0x1d / 255.0, green: 0x1d / 255.0, blue: 0x1f / 255.0, alpha: 1)

    static func foreground(dark: Bool) -> NSColor { dark ? darkForeground : lightForeground }

    /// The lowest contrast any text gets against its cell (SwiftTerm's
    /// `minimumContrast`, an ORCHESTRATOR PATCH). Programs choose their own
    /// truecolor text for the ground they expect (Claude Code's dark theme:
    /// light greys, pastel orange); on the light sheet that vanished, so
    /// light mode holds WCAG AA (4.5:1). Dark mode only lifts the dimmest.
    static func minimumContrast(dark: Bool) -> CGFloat { dark ? 3.5 : 4.5 }
    static func background(dark: Bool) -> NSColor { dark ? darkBackground : lightBackground }

    /// The 16 ANSI colors for the appearance.
    static func ansi(dark: Bool) -> [SwiftTerm.Color] {
        dark ? darkANSI : lightANSI
    }

    /// SwiftTerm's default (Terminal.app) palette with readable blues. Its
    /// blue (73,46,225) and bright blue (88,51,255) are deep violets that
    /// vanish on the #282c34 background, and Claude Code draws every
    /// markdown link in bright blue.
    private static let darkANSI = palette([
        (0, 0, 0), (194, 54, 33), (37, 188, 36), (173, 173, 39),
        (97, 175, 239), (211, 56, 211), (51, 187, 200), (203, 204, 205),
        (129, 131, 131), (252, 57, 31), (49, 231, 34), (234, 236, 35),
        (125, 196, 255), (249, 53, 248), (20, 240, 240), (233, 235, 235),
    ])

    /// Darker hues that read on the light sheet. "White" and bright white
    /// are greys: programs print emphasis in them assuming a dark ground,
    /// and true white vanishes on a light one.
    private static let lightANSI = palette([
        (0, 0, 0), (180, 36, 28), (24, 128, 38), (148, 112, 0),
        (28, 92, 206), (160, 40, 160), (0, 124, 146), (108, 108, 112),
        (88, 88, 92), (214, 48, 38), (34, 156, 50), (176, 138, 0),
        (40, 112, 240), (190, 58, 190), (0, 150, 172), (52, 52, 56),
    ])

    private static func palette(_ rgb: [(Int, Int, Int)]) -> [SwiftTerm.Color] {
        rgb.map { r, g, b in
            SwiftTerm.Color(red: UInt16(r) * 257, green: UInt16(g) * 257, blue: UInt16(b) * 257)
        }
    }
}
