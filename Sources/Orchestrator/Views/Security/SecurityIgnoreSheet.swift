import SwiftUI
import OrchestratorUI

/// Ignore… for one finding: a reason and a review date. Hoisted on
/// `AppState.securityIgnoreTarget` (presented from `ContentView`, never from
/// a row). Confirm goes to `SecurityActions.confirmIgnore`.
struct SecurityIgnoreSheet: View {
    let target: SecurityIgnoreTarget
    let confirm: (_ reason: String, _ reviewInDays: Int?) -> Void
    let cancel: () -> Void
    @State private var reason = ""
    @State private var review: ReviewChoice = .days30

    enum ReviewChoice: Int, CaseIterable, Identifiable {
        case days7 = 7, days30 = 30, days90 = 90, never = 0
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .days7: return "Review in 7 days"
            case .days30: return "Review in 30 days"
            case .days90: return "Review in 90 days"
            case .never: return "Never review"
            }
        }
        var days: Int? { self == .never ? nil : rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text("Ignore this finding").scaledFont(.headline)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.title).scaledFont(.system(size: 12, design: .monospaced))
                Text(target.projectName).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }
            TextField("Why (not reachable, test-only dependency, accepted risk…)", text: $reason, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
            Picker("Review", selection: $review) {
                ForEach(ReviewChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            Text("Ignored findings stay out of badges and alerts. A rescan reopens one when the installed version changes, and the review date puts it back in the list.")
                .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Ignore") { confirm(reason.trimmingCharacters(in: .whitespacesAndNewlines), review.days) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(AppShellTokens.paddingXXL)
        .frame(width: 440)
    }
}

#Preview("Ignore sheet") {
    SecurityIgnoreSheet(target: SecurityIgnoreTarget(findingID: "x", title: "undici 6.19.8 · CVE-2026-10421", projectName: "ringshadow"),
                        confirm: { _, _ in }, cancel: {})
}
