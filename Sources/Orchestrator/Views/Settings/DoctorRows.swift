import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// Colours of the four statuses, shared by the LEDs and the count pills.
enum DoctorPalette {
    static let ok = Color.green
    static let attention = Color.orange
    static let missing = Color.red
    static let off = Color.secondary

    static func color(for status: DoctorStatus) -> Color {
        switch status {
        case .ok: return ok
        case .attention: return attention
        case .missing: return missing
        case .off: return off
        }
    }
}

/// `14 ok`, `3 attention`, … in the header.
struct DoctorCountPill: View {
    let count: Int
    let noun: String
    let color: Color

    var body: some View {
        Text("\(count) \(noun)")
            .scaledFont(.caption)
            .bold()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(count == 0 ? 0.08 : 0.18))
            .foregroundStyle(count == 0 ? .secondary : color)
            .clipShape(Capsule())
    }
}

/// One group of the report: a header with the group's name and its muted
/// subtitle, then one `DoctorRow` per check.
struct DoctorGroupCard: View {
    let group: DoctorReportMarkdown.Group
    let onFix: (DoctorFixAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group.name).scaledFont(.subheadline).bold()
                if let subtitle = DoctorGroup(rawValue: group.name)?.subtitle {
                    Text("· \(subtitle)").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: Rectangle())
            ForEach(Array(group.checks.enumerated()), id: \.element.id) { index, check in
                if index > 0 { Divider().padding(.leading, 12) }
                DoctorRow(result: check, onFix: onFix)
            }
        }
        .background(Color.primary.opacity(0.03), in: Rectangle())
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08)))
    }
}

/// Status LED · name · detail (impact in the warning colour under it) ·
/// fix button, when the check named one.
struct DoctorRow: View {
    let result: DoctorCheckResult
    let onFix: (DoctorFixAction) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(DoctorPalette.color(for: result.status))
                .frame(width: 9, height: 9)
                .padding(.top, 4)
                .accessibilityLabel(result.status.rawValue)
            Text(result.name)
                .scaledFont(.callout)
                .bold()
                .frame(width: 150, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.detail)
                    .scaledFont(.callout)
                    .foregroundStyle(result.status == .off ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let impact = result.impact, !impact.isEmpty {
                    Text(impact)
                        .scaledFont(.caption)
                        .foregroundStyle(result.status == .missing ? DoctorPalette.missing : DoctorPalette.attention)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if case .copyCommand(let command)? = fixAction, result.status != .ok {
                    Text(command)
                        .scaledFont(.system(.caption, design: .monospaced))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let fix = fixAction, result.status != .ok {
                Button {
                    onFix(fix)
                } label: {
                    Label(fix.label, systemImage: fix.systemImage)
                        .scaledFont(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(result.fix ?? "")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var fixAction: DoctorFixAction? {
        DoctorFixAction.from(fix: result.fix)
    }
}
