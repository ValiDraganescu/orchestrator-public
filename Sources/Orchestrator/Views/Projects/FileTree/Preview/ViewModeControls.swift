import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The file viewer header's Soft Wrap toggle: lit while wrapping. Its
/// tooltip names the file type the choice is remembered for.
struct SoftWrapToggle: View {
    let isOn: Bool
    let typeLabel: String
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            WrapGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                .frame(width: 14, height: 14)
                .foregroundStyle(isOn ? Color.primary : Color.secondary)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                        .fill(isOn ? Color.accentColor.opacity(0.35) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Soft Wrap for \(typeLabel) (\u{2325}\u{2318}Z)")
        .accessibilityLabel("Soft Wrap")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Lines with a return hook: the soft-wrap mark.
private struct WrapGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h * 0.18))
        p.addLine(to: CGPoint(x: w, y: h * 0.18))
        p.move(to: CGPoint(x: 0, y: h * 0.5))
        p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.5))
        p.addArc(center: CGPoint(x: w * 0.72, y: h * 0.66), radius: h * 0.16, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: w * 0.5, y: h * 0.82))
        p.move(to: CGPoint(x: w * 0.6, y: h * 0.72))
        p.addLine(to: CGPoint(x: w * 0.5, y: h * 0.82))
        p.addLine(to: CGPoint(x: w * 0.6, y: h * 0.92))
        p.move(to: CGPoint(x: 0, y: h * 0.82))
        p.addLine(to: CGPoint(x: w * 0.25, y: h * 0.82))
        return p
    }
}

/// Editor only / Editor and Preview / Preview only, as JetBrains has it at
/// the top right of a Markdown editor. SVG calls the text "Source".
struct ViewModeGroup: View {
    let mode: FileViewMode
    /// "Editor" for Markdown, "Source" for SVG.
    let textName: String
    let select: (FileViewMode) -> Void

    var body: some View {
        HStack(spacing: 1) {
            button(.editor, symbol: "text.alignleft", help: "\(textName) Only (\u{2303}\u{2318}1)")
            button(.split, symbol: "rectangle.split.2x1", help: "\(textName) and Preview (\u{2303}\u{2318}2)")
            button(.preview, symbol: "eye", help: "Preview Only (\u{2303}\u{2318}3)")
        }
        .padding(1)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
    }

    private func button(_ value: FileViewMode, symbol: String, help: String) -> some View {
        let selected = mode == value
        return Button { select(value) } label: {
            Image(systemName: symbol)
                .scaledFont(.system(size: 11, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .frame(width: 26, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                        .fill(selected ? Color.primary.opacity(0.14) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// JSON's Format button (⌥⌘L): re-indents the text. Right-click for Minify.
struct FormatJSONButton: View {
    let format: () -> Void
    let minify: () -> Void

    var body: some View {
        Button(action: format) {
            Image(systemName: "text.badge.checkmark")
                .scaledFont(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Format JSON (\u{2325}\u{2318}L) \u{2014} right-click to minify")
        .accessibilityLabel("Format JSON")
        .contextMenu {
            Button("Format JSON", action: format)
            Button("Minify JSON", action: minify)
        }
    }
}
