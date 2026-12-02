import SwiftUI
import AppKit
import OrchestratorDatabases
import OrchestratorUI

/// Colors and small pieces shared by the Databases views, on top of
/// `AppShellTokens`; each follows the appearance (light / dark).
enum DatabasesStyle {
    static let local = appearancePair(0x3fb950, 0x1f8a32)
    static let staging = appearancePair(0xe3a13c, 0xb36b00)
    static let prod = appearancePair(0xf26d6d, 0xc93a3a)
    static let accent = Color.accentColor
    static let link = appearancePair(0x7cb7ff, 0x1f6fd6)
    static let keyword = appearancePair(0xc678dd, 0xa626a4)
    static let primaryKey = appearancePair(0xe5c07b, 0x9a6a00)
    /// Inputs: the system's text field ground and separator.
    static let field = Color(nsColor: .textBackgroundColor)
    static let fieldStroke = Color(nsColor: .separatorColor)
    /// A selected row: the accent, veiled.
    static let selection = Color.accentColor.opacity(0.22)
    static let mono = AppFont.system(size: 12, design: .monospaced)

    static func color(_ env: DatabaseEnvironment) -> Color {
        switch env {
        case .local: return local
        case .staging: return staging
        case .prod: return prod
        }
    }

    static func color(_ status: ConnectionStatus?) -> Color {
        switch status {
        case .connected: return local
        case .connecting: return staging
        case .failed: return prod
        default: return AppShellTokens.mutedDot
        }
    }

    static func color(_ severity: FindingSeverity) -> Color {
        switch severity {
        case .high: return prod
        case .medium: return staging
        case .low: return link
        case .info: return .secondary
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let ms = seconds * 1000
        if ms < 1000 { return "\(Int(ms.rounded())) ms" }
        return String(format: "%.2f s", seconds)
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

/// The environment dot (local green, staging orange, prod red).
struct EnvDot: View {
    let environment: DatabaseEnvironment
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(DatabasesStyle.color(environment)).frame(width: size, height: size)
    }
}

/// A rounded field background like the design's inputs.
struct FieldBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1).fill(DatabasesStyle.field))
            .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1).stroke(DatabasesStyle.fieldStroke, lineWidth: 1))
    }
}

extension View {
    func databaseField() -> some View { modifier(FieldBackground()) }
}

/// A count badge on a strip button (Inbox items, open findings).
struct CountBadge: View {
    let count: Int
    var color: Color = DatabasesStyle.accent

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .scaledFont(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(color))
        }
    }
}

extension DatabaseConnection {
    /// `writes ask` / `read-only`, as the strip and the tree say it.
    var writesLabel: String { writes == .readOnly ? "read-only" : "writes ask" }
}
