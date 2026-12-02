import AppKit
import SwiftUI

/// A color that is `dark` in dark appearance and `light` otherwise
/// (sRGB hex), so a view reads in both. Used by the Databases
/// palettes; semantic system colors come first where one exists.
func appearancePair(_ dark: Int, _ light: Int) -> Color {
    func ns(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
    let d = ns(dark), l = ns(light)
    return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l })
}
