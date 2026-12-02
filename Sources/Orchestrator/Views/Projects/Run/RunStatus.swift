import SwiftUI
import OrchestratorCore

/// Tiny status dot matching the standard run-status colour scheme.
struct RunStatusDot: View {
    let status: RunStatus

    var body: some View {
        Image(systemName: icon)
            .scaledFont(.system(size: 9))
            .foregroundStyle(tint)
            .frame(width: 14, height: 14)
            .help(help)
    }

    private var icon: String {
        switch status {
        case .idle: return "circle"
        case .starting: return "circle.dotted"
        case .running: return "circle.fill"
        case .exitedZero: return "checkmark.circle.fill"
        case .exitedNonZero: return "exclamationmark.circle.fill"
        }
    }

    private var tint: Color {
        switch status {
        case .idle: return Color.secondary.opacity(0.5)
        case .starting: return .yellow
        case .running: return .green
        case .exitedZero: return Color.secondary.opacity(0.7)
        case .exitedNonZero: return .red
        }
    }

    private var help: String {
        switch status {
        case .idle: return "Idle"
        case .starting: return "Starting\u{2026}"
        case .running: return "Running"
        case .exitedZero: return "Exited 0"
        case .exitedNonZero(let code): return "Exited \(code)"
        }
    }
}

/// Wraps content with a `@ObservedObject` binding to a possibly-nil
/// `RunSession`. Provides pattern — SwiftUI
/// requires `@ObservedObject` at the property declaration, so we hop
/// through an inner view when the session is non-nil.
struct RunSessionStatusObserver<Content: View>: View {
    let run: RunSession?
    let content: () -> Content

    var body: some View {
        if let run {
            ObservedRow(run: run, content: content)
        } else {
            content()
        }
    }

    private struct ObservedRow: View {
        @ObservedObject var run: RunSession
        let content: () -> Content
        var body: some View { content() }
    }
}
