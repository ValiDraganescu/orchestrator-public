import AppKit
import SwiftUI

/// PROTOTYPE — throwaway. One hue per top-level folder, shades by depth.
enum Palette {
    static func hue(_ node: Node, topCount: Int) -> Double {
        node.topIndex < 0 ? 0 : Double(node.topIndex) / Double(max(topCount, 1))
    }

    /// Folder fill: darker with depth. File fill: light, slightly saturated.
    static func nsFill(_ node: Node, depth: Int, topCount: Int) -> NSColor {
        let h = hue(node, topCount: topCount)
        if node.topIndex < 0 {   // root-level files / the root itself
            return node.isDir ? NSColor(white: 0.92, alpha: 1) : NSColor(white: 0.80, alpha: 1)
        }
        if node.isDir {
            let b = max(0.45, 0.88 - 0.07 * Double(depth))
            return NSColor(hue: h, saturation: 0.35, brightness: b, alpha: 1)
        }
        return NSColor(hue: h, saturation: 0.18, brightness: 0.97, alpha: 1)
    }

    static func fill(_ node: Node, depth: Int, topCount: Int) -> Color {
        Color(nsColor: nsFill(node, depth: depth, topCount: topCount))
    }

    static func nsText(forDir: Bool) -> NSColor { forDir ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.2, alpha: 1) }
}
