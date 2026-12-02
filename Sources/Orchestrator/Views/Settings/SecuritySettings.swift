import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// Settings → Security: where CVE Watch looks, how often, when it interrupts
/// you. Bound straight to `SecurityStore.settings` (its `didSet` persists);
/// the NVD key lives in the Keychain (`Secrets.nvdAPIKey`, read off main);
/// the watchlist is the store's.
struct SecuritySettingsPane: View {
    @EnvironmentObject private var store: SecurityStore

    var body: some View {
        SecuritySettingsForm(store: store)
    }
}

private struct SecuritySettingsForm: View {
    @ObservedObject var store: SecurityStore
    @State private var budget: FieldReports.Budget?
    @State private var watchlist: [String] = []
    @State private var newTerm = ""
    @State private var nvdKey = ""
    @State private var nvdKeyLoaded = false
    @State private var nvdKeyDirty = false
    @State private var nvdKeyRevealed = false
    @State private var nvdStatus: String?

    private var s: Binding<SecuritySettings> { $store.settings }

    var body: some View {
        Form {
            Section {
                Text("Where CVE Watch looks, how often, and when it interrupts you.")
                    .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }
            sources
            alerts
            autoFix
            fieldReports
            watchlistSection
            thisMac
            nvd
        }
        .formStyle(.grouped)
        .task(id: store.changeCount) {
            budget = await store.fieldReportBudget()
            watchlist = await store.watchlist()
        }
        .task {
            guard !nvdKeyLoaded else { return }
            let key = await Task.detached { Secrets.get(.nvdAPIKey) }.value
            nvdKey = key ?? ""
            nvdKeyLoaded = true
        }
    }

    // MARK: Sources

    private var sources: some View {
        Section("Sources") {
            sourceRow("CVE List", "github.com/CVEProject/cvelistV5 · new and updated IDs", s.cveList,
                      intervals: [(60, "Every minute"), (5 * 60, "Every 5 min"), (15 * 60, "Every 15 min"), (3600, "Hourly")])
            sourceRow("CISA KEV", "known exploited · drives the loudest alerts", s.kev,
                      intervals: [(15 * 60, "Every 15 min"), (3600, "Hourly"), (6 * 3600, "Every 6 h")])
            Toggle(isOn: s.nvdEnabled) {
                labelled("NVD", "CPE + NIST scores when NIST has them · on demand for unscored CVEs · API key below")
            }
            sourceRow("OSV.dev", "version ranges for packages · on lockfile change, and the full inventory", s.osv,
                      intervals: [(6 * 3600, "Every 6 h"), (12 * 3600, "Every 12 h"), (24 * 3600, "Daily")])
            sourceRow("EPSS", "chance of exploitation in 30 days · FIRST API, for findings", s.epss,
                      intervals: [(6 * 3600, "Every 6 h"), (24 * 3600, "Daily")])
            sourceRow("Package registries", "newest release of each direct dependency of a starred project · npm, PyPI, crates.io, Go proxy, RubyGems, Packagist, git tags for SwiftPM · the Outdated view", s.releases,
                      intervals: [(3 * 3600, "Every 3 h"), (6 * 3600, "Every 6 h"), (12 * 3600, "Every 12 h"), (24 * 3600, "Daily")])
            HStack {
                labelled("Main branches", "each project's report is its default branch, read from git: fetched this often, rescanned when it moved, every worktree re-checked against it")
                Spacer()
                let intervals: [(TimeInterval, String)] = [(5 * 60, "Every 5 min"), (15 * 60, "Every 15 min"), (3600, "Hourly"), (6 * 3600, "Every 6 h")]
                Picker("", selection: s.mainSyncInterval) {
                    ForEach(intervals, id: \.0) { interval, label in Text(label).tag(interval) }
                    if !intervals.contains(where: { $0.0 == store.settings.mainSyncInterval }) {
                        Text(Self.intervalLabel(store.settings.mainSyncInterval)).tag(store.settings.mainSyncInterval)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
            }
            Text("Each source keeps its own schedule; Sync now in the Security tab runs them all at once.")
                .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private func sourceRow(_ title: String, _ detail: String, _ source: Binding<SecuritySettings.Source>,
                           intervals: [(TimeInterval, String)]) -> some View {
        HStack {
            Toggle(isOn: source.enabled) { labelled(title, detail) }
            Picker("", selection: source.interval) {
                ForEach(intervals, id: \.0) { interval, label in Text(label).tag(interval) }
                if !intervals.contains(where: { $0.0 == source.wrappedValue.interval }) {
                    Text(Self.intervalLabel(source.wrappedValue.interval)).tag(source.wrappedValue.interval)
                }
            }
            .labelsHidden()
            .frame(width: 140)
            .disabled(!source.wrappedValue.enabled)
        }
    }

    static func intervalLabel(_ interval: TimeInterval) -> String {
        if interval < 3600 { return "Every \(Int(interval / 60)) min" }
        if interval < 86_400 { return "Every \(Int(interval / 3600)) h" }
        return "Every \(Int(interval / 86_400)) d"
    }

    // MARK: Alerts

    private var alerts: some View {
        Section("Alerts") {
            Toggle(isOn: s.phoneAlarmOnKEV) {
                labelled("Phone alarm", "through the bridge, like reminders · a known exploited CVE in a project")
            }
            Picker(selection: s.notificationMinimum) {
                ForEach([Severity.low, .medium, .high, .critical], id: \.self) { Text("\($0.label) or worse").tag($0) }
            } label: {
                labelled("Mac notification", "click opens the project's Security page · a finding in a project at or above")
            }
            Picker(selection: s.badgeMinimum) {
                ForEach([Severity.low, .medium, .high, .critical], id: \.self) { Text("\($0.label) or worse").tag($0) }
            } label: {
                labelled("Badges", "Library row, starred chip, tab strip")
            }
            Picker(selection: s.releaseAlerts) {
                ForEach(ReleaseAlertLevel.allCases, id: \.self) { Text($0.label).tag($0) }
            } label: {
                labelled("New releases", "Mac notification when a direct dependency of a starred project has a newer release · one per project and check · click opens Outdated")
            }
            .disabled(!store.settings.releases.enabled)
            Picker(selection: s.unscoredTreatedAs) {
                ForEach([Severity.low, .medium, .high, .critical], id: \.self) { Text("Treat as \($0.label)").tag($0) }
            } label: {
                labelled("Unscored CVEs", "no CNA or NVD score yet (common since Apr 2026)")
            }
        }
    }

    // MARK: Auto-fix

    private var autoFix: some View {
        Section("Fix agents") {
            Toggle(isOn: s.autoFixKEV) {
                labelled("Start a fix agent by itself for known exploited", "own worktree, never pushes · No fix published starts Mitigate instead")
            }
            Toggle(isOn: s.autoFixCritical) {
                labelled("Also for Critical", "same rule for Critical findings that are not in KEV")
            }
            Stepper(value: s.maxAutoFixPerProject, in: 1...8) {
                labelled("At most per project", "\(store.settings.maxAutoFixPerProject) automatic agent\(store.settings.maxAutoFixPerProject == 1 ? "" : "s") running")
            }
            Stepper(value: s.maxAutoFixTotal, in: 1...16) {
                labelled("At most in all", "\(store.settings.maxAutoFixTotal) automatic agents across projects · extra ones queue")
            }
        }
    }

    // MARK: Field reports

    private var fieldReports: some View {
        Section("Field reports (Grok · X + web)") {
            Toggle(isOn: s.fieldReportsAuto) {
                labelled("Run automatically for KEV, Critical or no fix, in a project", "others on demand · one report per CVE, shared by all projects")
            }
            Toggle(isOn: s.fieldReportsRefresh) {
                labelled("Refresh while the finding is open", "when the record changes, else daily for 7 days")
            }
            HStack {
                labelled("Daily budget", budgetDetail)
                Spacer()
                TextField("", value: s.fieldReportDailyBudgetUSD, format: .currency(code: "USD"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private var budgetDetail: String {
        var text = "about \(SecurityFormatting.usd(FieldReports.estimatedCostUSD)) a report at low effort"
        if let budget { text += " · today \(SecurityFormatting.usd(budget.spentTodayUSD))" }
        if store.fieldReportsInFlight > 0 { text += " · \(store.fieldReportsInFlight) running" }
        return text
    }

    // MARK: Watchlist

    private var watchlistSection: some View {
        Section("Watchlist") {
            Text("Vendors, products or words matched against every new record, for things that are not in a lockfile (your Mac, servers, tools).")
                .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            FlowChips(terms: watchlist) { term in
                Chip(label: term, color: .secondary, style: .outlined)
                    .contextMenu { Button("Remove “\(term)”") { Task { await store.removeWatchlistTerm(term) } } }
            }
            HStack {
                TextField("Add a term (macOS, Caddy, Coolify…)", text: $newTerm)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addTerm)
                Button("Add", action: addTerm)
                    .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func addTerm() {
        let term = newTerm.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        newTerm = ""
        Task { await store.addWatchlistTerm(term) }
    }

    // MARK: This Mac

    private var thisMac: some View {
        Section("This Mac") {
            sourceRow("Nix profile · Docker images · Homebrew when installed", "matched by product name against new records · Fix with agent is not offered here",
                      s.thisMac, intervals: [(6 * 3600, "Every 6 h"), (24 * 3600, "Daily"), (7 * 86_400, "Weekly")])
            HStack {
                let summary = store.thisMacSummary
                labelled("Open findings", summary.isEmpty ? "none" : "\(summary.open) open · \(summary.possible) by name only")
                Spacer()
                Button("Rescan This Mac") { Task { await store.rescanThisMac() } }
            }
        }
    }

    // MARK: NVD key

    private var nvd: some View {
        Section("NVD API key") {
            Text("Optional. Stored in the system Keychain. 50 requests per 30 s with it, 5 without; NIST enriches few CVEs since April 2026, so the app never waits on it.")
                .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Group {
                    if nvdKeyRevealed {
                        TextField("API key", text: $nvdKey)
                    } else {
                        SecureField("API key", text: $nvdKey)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .onChange(of: nvdKey) { _, _ in if nvdKeyLoaded { nvdKeyDirty = true } }
                Button(nvdKeyRevealed ? "Hide" : "Show") { nvdKeyRevealed.toggle() }.buttonStyle(.borderless)
            }
            HStack(spacing: 8) {
                Button("Save") { saveKey() }.buttonStyle(.borderedProminent).disabled(!nvdKeyDirty)
                Button("Clear") { clearKey() }.disabled(nvdKey.isEmpty)
                Spacer()
                if let nvdStatus {
                    Text(nvdStatus).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
        }
    }

    private func saveKey() {
        let key = nvdKey
        Task {
            let ok = await Task.detached { Secrets.set(.nvdAPIKey, value: key) }.value
            nvdStatus = ok ? "Saved to the Keychain" : "Could not write to the Keychain"
            nvdKeyDirty = !ok
        }
    }

    private func clearKey() {
        nvdKey = ""
        Task {
            let ok = await Task.detached { Secrets.delete(.nvdAPIKey) }.value
            nvdStatus = ok ? "Removed from the Keychain" : "Could not remove the key"
            nvdKeyDirty = false
        }
    }

    private func labelled(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
            Text(detail).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
        }
    }
}
