import SwiftUI

/// Single-letter (or short-glyph) badge in a colored rounded square.
/// Used for project icons, domain badges, and IntelliJ-style run-
/// config badges. Sized to fit a parent `.frame` — give it the size
/// you want and it scales the text accordingly.
public struct LetterBadge: View {
    let letter: String
    let color: Color
    let size: CGFloat
    let textColor: Color

    public init(
        letter: String,
        color: Color,
        size: CGFloat = 18,
        textColor: Color = .white
    ) {
        self.letter = letter
        self.color = color
        self.size = size
        self.textColor = textColor
    }

    public var body: some View {
        Text(letter)
            .scaledFont(.system(size: size * 0.55, weight: .bold, design: .rounded))
            .foregroundStyle(textColor)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(color)
            )
    }

    private var cornerRadius: CGFloat {
        // Roughly 25% of the badge's edge — gives the same visual
        // weight at 14pt and 44pt.
        max(3, size * 0.22)
    }
}
