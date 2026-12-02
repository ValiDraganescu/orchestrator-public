import AppKit

/// Capture name → color. One Dark in dark appearance, One Light in light:
/// every color is a dynamic `NSColor`, resolved when the editor draws, so
/// the editor follows the window's appearance. Names are matched
/// most-specific first (`function.method` → `function`), so any grammar's
/// dotted captures land on a color; unknown ones keep the default text
/// color.
public enum SyntaxTheme {
    public static let background = pair(0x282c34, 0xfafafa)
    public static let text = pair(0xabb2bf, 0x383a42)
    public static let gutterText = pair(0x5c6370, 0x9d9d9f)
    public static let gutterCurrent = pair(0xabb2bf, 0x383a42)
    /// The ↪ on a wrapped line's continuation rows.
    public static let gutterContinuation = pair(0x4b5263, 0xc2c2c4)
    static let gutterContinuationCurrent = pair(0x7f848e, 0x8a8a90)
    /// Behind every row of the caret's line, in the text and the gutter.
    public static let currentLine = pair(0x2c313c, 0xf0f0f1)
    /// Diff rows (`DiffView`): added and removed lines banded behind the
    /// text, a stronger tint in the gutter, and the gap rows between hunks.
    static let diffAdded = pair(0x2f3d35, 0xe6f6e8)
    static let diffAddedGutter = pair(0x37503c, 0xc9ecd0)
    static let diffRemoved = pair(0x40303a, 0xfbe9e9)
    static let diffRemovedGutter = pair(0x5a3a42, 0xf5cfd0)
    static let diffGap = pair(0x2f343f, 0xeeeff2)
    static let diffGapText = pair(0x7f848e, 0x8a8a90)
    public static let selection = pair(0x3e4451, 0xd7e3f8)
    public static let cursor = pair(0x528bff, 0x526fff)

    public static let red = pair(0xe06c75, 0xe45649)
    public static let green = pair(0x98c379, 0x50a14f)
    public static let yellow = pair(0xe5c07b, 0xc18401)
    public static let blue = pair(0x61afef, 0x4078f2)
    public static let purple = pair(0xc678dd, 0xa626a4)
    public static let cyan = pair(0x56b6c2, 0x0184bc)
    public static let orange = pair(0xd19a66, 0x986801)
    public static let comment = pair(0x7f848e, 0xa0a1a7)

    private static let colors: [String: NSColor] = [
        "comment": comment,
        "spell": comment,
        "keyword": purple,
        "conditional": purple,
        "repeat": purple,
        "include": purple,
        "exception": purple,
        "string": green,
        "string.special": cyan,
        "string.special.key": red,
        "string.escape": cyan,
        "string.regexp": cyan,
        "escape": cyan,
        "character": green,
        "number": orange,
        "float": orange,
        "boolean": orange,
        "constant": orange,
        "constant.builtin": orange,
        "function": blue,
        "function.builtin": cyan,
        "function.macro": cyan,
        "method": blue,
        "constructor": yellow,
        "type": yellow,
        "type.builtin": yellow,
        "namespace": yellow,
        "module": yellow,
        "attribute": orange,
        "storageclass": purple,
        "parameter": text,
        "property": red,
        "field": red,
        "variable.member": red,
        "variable.builtin": red,
        "variable.parameter": text,
        "variable": text,
        "label": red,
        "tag": red,
        "operator": cyan,
        "punctuation": text,
        "punctuation.special": purple,
        "embedded": text,
        "text.title": red,
        "text.strong": orange,
        "text.emphasis": purple,
        "text.literal": green,
        "text.uri": cyan,
        "text.reference": blue,
        "markup.heading": red,
        "markup.link": blue,
        "markup.raw": green,
    ]

    /// The color for a capture, or nil to leave the default.
    public static func color(for capture: String) -> NSColor? {
        var name = Substring(capture)
        while true {
            if let color = colors[String(name)] { return color }
            guard let dot = name.lastIndex(of: ".") else { return nil }
            name = name[..<dot]
        }
    }

    /// A color that is `dark` in dark appearance and `light` otherwise.
    static func pair(_ dark: Int, _ light: Int) -> NSColor {
        let darkColor = hex(dark), lightColor = hex(light)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
        }
    }

    private static func hex(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255,
                green: CGFloat((value >> 8) & 0xff) / 255,
                blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}
