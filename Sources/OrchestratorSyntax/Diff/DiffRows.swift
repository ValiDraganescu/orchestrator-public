import SwiftUI
import OrchestratorShared
import OrchestratorUI

/// A hunk's header row: the unchanged lines left out above it and the
/// declaration git names; a header that isn't `@@` (a whole file) as is.
struct DiffHunkRow: View {
    let header: String
    let section: String
    let hidden: Int?
    let fontSize: CGFloat

    var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            if let hidden, hidden > 0 {
                Text("⋯ \(hidden) unchanged \(hidden == 1 ? "line" : "lines")")
                    .scaledFont(.system(size: fontSize - 1))
                    .foregroundStyle(.secondary)
            }
            Text(section.isEmpty && hidden == nil ? header : section)
                .scaledFont(.system(size: fontSize - 1, design: .monospaced))
                .foregroundStyle(Color.blue.opacity(0.9))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.05), in: Rectangle())
        .contentShape(Rectangle())
    }
}

/// One diff line: its gutters (old · new unified, one per side split) ·
/// sign · text. `line` nil is the blank side of a split pair.
struct DiffLineRow: View {
    let line: FileDiff.Line?
    let numbers: [Int?]
    let text: AttributedString
    let mark: DiffMark?
    let isSelected: Bool
    let wraps: Bool
    let fontSize: CGFloat
    let gutterWidth: CGFloat

    private var tint: Color {
        switch line?.kind {
        case .added: return DiffPalette.added.opacity(0.10)
        case .removed: return DiffPalette.deleted.opacity(0.10)
        case .context: return .clear
        case nil: return Color.primary.opacity(0.03)
        }
    }

    private var sign: (String, Color) {
        switch line?.kind {
        case .added: return ("+", DiffPalette.added)
        case .removed: return ("−", DiffPalette.deleted)
        case .context, nil: return ("", .clear)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(numbers.enumerated()), id: \.offset) { i, number in
                gutter(number, marked: i == 0 && mark != nil)
            }
            Text(sign.0)
                .scaledFont(.system(size: fontSize, design: .monospaced))
                .foregroundStyle(sign.1)
                .frame(width: 16)
            if line != nil {
                Text(text)
                    .scaledFont(.system(size: fontSize, design: .monospaced))
                    .foregroundStyle(Color(nsColor: SyntaxTheme.text))
                    .lineLimit(wraps ? nil : 1)
                    .fixedSize(horizontal: !wraps, vertical: true)
                    .padding(.trailing, AppShellTokens.paddingL)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(isSelected ? Color.accentColor.opacity(0.22) : tint, in: Rectangle())
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle().fill(Color.accentColor).frame(width: 3)
            } else if let mark {
                Rectangle().fill(mark.isSelected ? mark.color : mark.color.opacity(0.6)).frame(width: 3)
            }
        }
        .contentShape(Rectangle())
        .help(mark?.help ?? "")
    }

    private func gutter(_ number: Int?, marked: Bool) -> some View {
        HStack(spacing: 2) {
            if marked, let mark {
                Image(systemName: "circle.fill")
                    .scaledFont(.system(size: 6))
                    .foregroundStyle(mark.color)
            }
            Spacer(minLength: 0)
            Text(number.map(String.init) ?? "")
                .scaledFont(.system(size: fontSize - 1, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .frame(width: gutterWidth - 6)
        .padding(.trailing, 6)
        .frame(maxHeight: .infinity)
        .background(Color.black.opacity(0.15), in: Rectangle())
    }
}
