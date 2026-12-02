import AppKit

/// The find tints every viewer uses, on One Dark: every match amber, the
/// current one brighter (outlined in the editor, whose selection covers
/// its fill; with dark text where it's filled solid).
public enum FindColors {
    public static let match = NSColor(calibratedRed: 0.90, green: 0.70, blue: 0.25, alpha: 0.33)
    public static let current = NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.20, alpha: 0.85)
    public static let currentOutline = NSColor(calibratedRed: 1.0, green: 0.68, blue: 0.30, alpha: 0.95)
    /// Text over `current`.
    public static let currentText = NSColor(calibratedRed: 0x28 / 255.0, green: 0x2c / 255.0, blue: 0x34 / 255.0, alpha: 1)
}
