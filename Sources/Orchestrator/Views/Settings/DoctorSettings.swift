import AppKit
import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// Settings → Doctor. One report for everything the app leans on, the same
/// `DoctorReport` the `doctor` MCP tool returns. Opens on the registry's
/// cached report (instant) and runs the checks when there is none; "Run
/// again" refreshes; "Copy report" puts the Markdown rendering on the
/// clipboard. Rows and group cards live in `DoctorRows.swift`.
struct DoctorSettings: View {
    @StateObject private var model = DoctorPaneModel()
    @AppStorage(SettingsTab.storageKey) private var selectedTab: SettingsTab = .doctor
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let report = model.report {
                    ForEach(DoctorReportMarkdown.groups(of: report), id: \.name) { group in
                        DoctorGroupCard(group: group) { fix in
                            fix.perform { selectedTab = $0 }
                        }
                    }
                } else if model.running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking…").scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
                    }
                    .padding(.top, 8)
                } else {
                    Text("No report yet.").scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { model.appear() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Doctor").scaledFont(.title3).bold()
                Spacer()
                if model.running {
                    ProgressView().controlSize(.small)
                }
                Button("Run again") { model.run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running)
                Button(copied ? "Copied" : "Copy report") { copyReport() }
                    .disabled(model.report == nil)
            }
            if let report = model.report {
                HStack(spacing: 6) {
                    DoctorCountPill(count: report.summary.ok, noun: "ok", color: DoctorPalette.ok)
                    DoctorCountPill(count: report.summary.attention, noun: "attention", color: DoctorPalette.attention)
                    DoctorCountPill(count: report.summary.missing, noun: "missing", color: DoctorPalette.missing)
                    if report.summary.off > 0 {
                        DoctorCountPill(count: report.summary.off, noun: "off", color: DoctorPalette.off)
                    }
                    Spacer(minLength: 8)
                    Text("ran \(Text(report.ranAt, style: .relative)) ago · \(seconds(report.durationMs))")
                        .scaledFont(.caption)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                Text(report.message)
                    .scaledFont(.callout)
                    .foregroundStyle(report.ok ? .secondary : DoctorPalette.attention)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else {
                Text("Checks every CLI, model, secret, service and permission Orchestrator depends on, and says what is missing and how to fix it.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func seconds(_ ms: Int) -> String {
        String(format: "%.1fs", Double(ms) / 1000)
    }

    private func copyReport() {
        guard let report = model.report else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(DoctorReportMarkdown.render(report), forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// Drives the pane: the cached report first, a run when asked (or when
/// there is nothing cached). The run happens on the registry actor, off
/// the main thread; only the result lands back here.
@MainActor
final class DoctorPaneModel: ObservableObject {
    @Published private(set) var report: DoctorReport?
    @Published private(set) var running = false

    func appear() {
        Task {
            if let cached = await DoctorRegistry.shared.cached {
                report = cached
            } else {
                run()
            }
        }
    }

    func run() {
        guard !running else { return }
        running = true
        Task {
            let fresh = await DoctorRegistry.shared.run()
            report = fresh
            running = false
        }
    }
}
