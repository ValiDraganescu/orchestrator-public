import AppKit

/// A completion kind's badge, Xcode's way: a letter on a rounded square in
/// the kind's color (methods and functions blue, types purple, values teal,
/// snippets orange, keywords and words grey).
enum CompletionKindBadge {
    static func letter(_ kind: CompletionKind) -> String {
        switch kind {
        case .method, .constructor: return "M"
        case .function: return "ƒ"
        case .class: return "C"
        case .struct: return "S"
        case .enum: return "E"
        case .interface: return "I"
        case .typeParameter: return "T"
        case .property: return "P"
        case .field: return "F"
        case .variable, .value: return "V"
        case .constant: return "K"
        case .enumMember: return "e"
        case .module: return "N"
        case .keyword: return "k"
        case .snippet: return "S"
        case .file: return "F"
        case .folder: return "D"
        case .reference: return "R"
        case .event: return "E"
        case .operator: return "±"
        case .unit: return "U"
        case .color: return "●"
        case .text: return "a"
        }
    }

    static func color(_ kind: CompletionKind) -> NSColor {
        switch kind {
        case .method, .function, .constructor: return SyntaxTheme.pair(0x4f8ef7, 0x3a6fd8)
        case .class, .struct, .enum, .interface, .typeParameter: return SyntaxTheme.pair(0xb07ee0, 0x8b4fc4)
        case .property, .field, .variable, .value, .constant, .enumMember: return SyntaxTheme.pair(0x3cb3a3, 0x228a7c)
        case .snippet: return SyntaxTheme.pair(0xe0913a, 0xc7741c)
        case .module, .file, .folder, .reference: return SyntaxTheme.pair(0xb39064, 0x8f6c40)
        case .keyword, .operator, .unit, .event, .color, .text: return SyntaxTheme.pair(0x7f848e, 0x8a8a90)
        }
    }

    /// The badge drawn as an image `size` points square.
    static func image(_ kind: CompletionKind, size: CGFloat) -> NSImage {
        let letter = letter(kind)
        let color = color(kind)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: size * 0.22, yRadius: size * 0.22)
            color.withAlphaComponent(0.2).setFill()
            path.fill()
            color.withAlphaComponent(0.85).setStroke()
            path.lineWidth = 1
            path.stroke()
            let font = NSFont.systemFont(ofSize: size * 0.62, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let text = letter as NSString
            let measured = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: rect.midX - measured.width / 2, y: rect.midY - measured.height / 2), withAttributes: attributes)
            return true
        }
    }
}
