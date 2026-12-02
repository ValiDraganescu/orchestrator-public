import AppKit
import SwiftUI

/// Git's change colors: added, deleted, modified, renamed. The diff view
/// tints its lines with them and the app's git marks (`GitColors`) use the
/// same values. Brighter in dark appearance, deeper in light so they read
/// as text on a light ground.
public enum DiffPalette {
    public static let added = pair(dark: (0.34, 0.83, 0.39), light: (0.10, 0.50, 0.18))
    public static let deleted = pair(dark: (0.96, 0.44, 0.40), light: (0.80, 0.20, 0.18))
    public static let modified = pair(dark: (0.89, 0.63, 0.27), light: (0.62, 0.37, 0.0))
    public static let renamed = pair(dark: (0.42, 0.71, 1.0), light: (0.12, 0.42, 0.86))

    private static func pair(dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> Color {
        let d = NSColor(srgbRed: dark.0, green: dark.1, blue: dark.2, alpha: 1)
        let l = NSColor(srgbRed: light.0, green: light.1, blue: light.2, alpha: 1)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l
        })
    }
}
