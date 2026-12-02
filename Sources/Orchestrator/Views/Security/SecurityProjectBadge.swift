import SwiftUI
import OrchestratorSecurity

/// The starred chip's and the picker row's security badge: the project's
/// worst open finding (`KEV`, else the count coloured by severity) from the
/// store's per-project summary. Observes the summaries, never rows.
struct SecurityProjectBadge: View {
    let projectID: UUID
    @EnvironmentObject private var security: SecurityStore

    var body: some View {
        if let summary = security.projectSummaries[projectID], !summary.isEmpty {
            SecurityBadgePill(summary: summary)
        }
    }
}
