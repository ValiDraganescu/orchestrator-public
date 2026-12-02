import CoreGraphics
import Foundation

/// A colour as hue/saturation/brightness in 0…1, the form both AppKit and
/// SwiftUI take directly. Deliberately not an `NSColor` or a `Color`: the
/// palette is a rule about the tree, and keeping it in plain numbers is what
/// lets it be asserted in a test without a UI framework.
public struct TreemapHSB: Equatable {

    public let hue: Double
    public let saturation: Double
    public let brightness: Double

    public init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
    }

    /// Gray of a given brightness — hue is meaningless at zero saturation.
    public static func gray(_ white: Double) -> TreemapHSB {
        TreemapHSB(hue: 0, saturation: 0, brightness: white)
    }
}

/// The treemap palette: one hue per top-level folder, shaded by depth, so a
/// glance at the canvas reads as "this much of the project is `Sources/`".
///
/// The hue key is `TreemapNode.topIndex` — the index of a node's top-level
/// folder ancestor — which the scanner stamps during aggregation. `-1` means
/// the node has no such ancestor (the root itself, or a file sitting directly
/// in the root); those are gray, so the coloured area is exactly the part of
/// the project that lives in folders.
public enum TreemapColors {

    /// Fill for one tile. Deterministic: the same node, depth and top-level
    /// count always give the same colour, which is what keeps the canvas from
    /// shimmering across re-layouts.
    public static func fill(for node: TreemapNode, depth: Int, topCount: Int) -> TreemapHSB {
        guard node.topIndex >= 0 else {
            return .gray(node.isDir ? 0.92 : 0.80)
        }
        let hue = Double(node.topIndex) / Double(max(topCount, 1))
        if node.isDir {
            // Each level down is a shade darker, with a floor so a deep folder
            // never turns to mud.
            return TreemapHSB(
                hue: hue,
                saturation: 0.35,
                brightness: max(0.45, 0.88 - 0.07 * Double(depth)))
        }
        // Files are near-white washes of their folder's hue: they are the leaf
        // area, and they must not out-shout the folders that group them.
        return TreemapHSB(hue: hue, saturation: 0.18, brightness: 0.97)
    }

    /// Tile border: black at 12%.
    public static let strokeAlpha: Double = 0.12

    public static let titleAlpha: Double = 0.85

    public static let subtitleAlpha: Double = 0.55

    /// 13pt for a depth-1 name, 12pt deeper. The subtitle is 2pt smaller.
    public static func titleFontSize(depth: Int) -> CGFloat {
        depth <= 1 ? 13 : 12
    }

    /// The subtitle font size that goes with `titleFontSize(depth:)`.
    public static func subtitleFontSize(depth: Int) -> CGFloat {
        titleFontSize(depth: depth) - 2
    }
}
