import SwiftUI
import OrchestratorCore

extension WorktreeColor {
    /// System colors so the tint adapts to light / dark appearance.
    var swiftUIColor: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .orange: return .orange
        case .yellow: return .yellow
        case .teal: return .teal
        case .indigo: return .indigo
        case .mint: return .mint
        case .red: return .red
        case .brown: return .brown
        }
    }
}
