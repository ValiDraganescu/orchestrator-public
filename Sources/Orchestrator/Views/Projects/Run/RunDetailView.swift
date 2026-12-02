import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// Detail pane for a selected run configuration. Shows the configured
/// command + status pill, the toolbar buttons (Start / Stop / Restart /
/// Edit), and the tailing PTY output via `RunSessionOutputView` (the
/// info-pane component).
///
/// The detail observes the live `RunSession` (if one exists for this
/// project + config) so status transitions re-render just the toolbar
/// and pill, not the surrounding pane.
struct RunDetailView: View {
    let projectPath: String
    /// The picked worktree (`AppState.runCheckout`); nil = main checkout.
    let checkout: String?
    let configName: String
    @EnvironmentObject private var configStore: RunConfigStore
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            if let config = currentConfig {
                toolbar(config: config)
                body(config: config)
                    .contentSheet()
                    .padding([.horizontal, .bottom], AppShellTokens.paddingM)
            } else {
                missingState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var currentConfig: RunConfig? {
        try? configStore.read(projectRoot: projectPath, name: configName)
    }

    private var run: RunSession? {
        store.runSession(forProjectRoot: projectPath, configName: configName, checkout: checkout)
    }

    private func toolbar(config: RunConfig) -> some View {
        RunSessionStatusObserver(run: run) {
            HStack(spacing: AppShellTokens.paddingM) {
                Image(systemName: "play.rectangle")
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(config.name)
                    .scaledFont(.headline)
                Label(checkout.map { ($0 as NSString).lastPathComponent } ?? "main checkout",
                      systemImage: checkout == nil ? "house" : "arrow.triangle.branch")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .help(RunSession.resolvedCwd(config.cwd, projectRoot: projectPath, checkout: checkout))
                RunEnvSetLabel(projectPath: projectPath, envSet: config.envSet)
                statusPill
                if let run {
                    PortChipStrip(run: run)
                }
                Spacer()
                toolbarButtons(config: config)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            // On the window's ground; its buttons are the system's glass.
            .buttonStyle(.glass)
        }
    }

    private var statusPill: some View {
        let status = run?.status ?? .idle
        return HStack(spacing: 6) {
            RunStatusDot(status: status)
            Text(statusText(status))
                .scaledFont(.system(size: 11, weight: .medium))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(Color.primary.opacity(0.06))
        )
    }

    private func toolbarButtons(config: RunConfig) -> some View {
        let live = isLive
        return HStack(spacing: AppShellTokens.paddingS) {
            Button {
                start(config: config)
            } label: {
                Label("Start", systemImage: "play.fill")
            }
            .disabled(live)
            Button {
                stop()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .disabled(!live)
            Button {
                restart(config: config)
            } label: {
                Label("Restart", systemImage: "arrow.clockwise")
            }
            Button {
                state.runConfigEditTarget = .edit(projectPath: projectPath, configName: configName)
            } label: {
                Label("Edit Config", systemImage: "pencil")
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private func body(config: RunConfig) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            commandHeader(config: config)
            Divider()
            if let run {
                RunSessionOutputView(run: run)
            } else {
                emptyOutputState(config: config)
            }
        }
    }

    private func commandHeader(config: RunConfig) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: AppShellTokens.paddingS) {
                Text("Command")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Spacer()
                if let cwd = config.cwd, !cwd.isEmpty {
                    Text("cwd: \(cwd)")
                        .scaledFont(.caption2)
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                }
            }
            Text(config.command)
                .scaledFont(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AppShellTokens.panelBackground.opacity(0.5))
    }

    private func emptyOutputState(config: RunConfig) -> some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Spacer()
            Image(systemName: "play.circle")
                .scaledFont(.system(size: 36))
                .foregroundStyle(AppShellTokens.tertiaryInk)
            Text("Not running")
                .scaledFont(.system(size: 13, weight: .semibold))
            Text("Press Start to spawn the run command.")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
            Button {
                start(config: config)
            } label: {
                Label("Start", systemImage: "play.fill")
                    .padding(.horizontal, AppShellTokens.paddingM)
                    .padding(.vertical, AppShellTokens.paddingXS)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var missingState: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "exclamationmark.triangle")
                .scaledFont(.system(size: 30))
                .foregroundStyle(AppShellTokens.tertiaryInk)
            Text("Run configuration not found")
                .scaledFont(.headline)
            Text("\(configName) is no longer on disk.")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isLive: Bool {
        guard let r = run else { return false }
        switch r.status {
        case .starting, .running: return true
        default: return false
        }
    }

    private func statusText(_ status: RunStatus) -> String {
        switch status {
        case .idle: return "Idle"
        case .starting: return "Starting\u{2026}"
        case .running: return "Running"
        case .exitedZero: return "Exited 0"
        case .exitedNonZero(let code): return "Exited \(code)"
        }
    }

    private func start(config: RunConfig) {
        _ = try? store.startRun(projectRoot: projectPath, config: config, checkout: checkout)
    }

    private func stop() {
        store.stopRun(projectRoot: projectPath, configName: configName, checkout: checkout)
    }

    private func restart(config: RunConfig) {
        store.restartRun(projectRoot: projectPath, config: config, checkout: checkout)
    }
}

/// Horizontal strip of port chips for a run. Renders one chip per
/// detected port; observes the `RunSession` so chips appear/disappear
/// as ports are discovered or cleared. Owns a local
/// `LocalProxyMonitor` so this view doesn't need a shared one in the app
/// scope — when this strip leaves the view tree the monitor stops.
struct PortChipStrip: View {
    @ObservedObject var run: RunSession
    @StateObject private var localProxy = LocalProxyMonitor()

    var body: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            ForEach(run.detectedPorts, id: \.self) { port in
                PortChip(port: port, proxyState: localProxy.status)
            }
        }
        .onAppear { localProxy.start() }
        .onDisappear { localProxy.stop() }
    }
}

/// Single port chip. If `~/.local/dev-certs` maps a subdomain to
/// `localhost:<port>`, render a globe-icon link to
/// `https://<subdomain>`; otherwise show a muted `http://localhost:<port>`
/// fallback with a help tooltip. When a mapping exists but the local
/// HTTPS proxy is `.stopped`, swap to a warning-tinted shield variant —
/// clicking would just `ERR_CONNECTION_REFUSED`. `LocalhostSubdomains.listMappings()`
/// is a pure file read, safe to call from a body computed property.
struct PortChip: View {
    let port: Int
    let proxyState: LocalProxyMonitor.Status

    private var mapping: LocalhostSubdomains.Mapping? {
        let (_, mappings) = LocalhostSubdomains.listMappings()
        let target = "localhost:\(port)"
        return mappings.first { $0.target == target }
    }

    var body: some View {
        if let mapping {
            let proxyDown = proxyState == .stopped
            Link(destination: URL(string: "https://\(mapping.subdomain)")!) {
                Chip(
                    label: mapping.subdomain,
                    color: proxyDown ? .orange : .accentColor,
                    icon: proxyDown ? "exclamationmark.shield" : "globe",
                    size: .regular
                )
            }
            .buttonStyle(.plain)
            .help(proxyDown
                  ? "https://\(mapping.subdomain) → localhost:\(port). Local HTTPS proxy is not running — start it from the sidebar status strip."
                  : "https://\(mapping.subdomain) → localhost:\(port)")
        } else {
            Link(destination: URL(string: "http://localhost:\(port)")!) {
                Chip(
                    label: ":\(port)",
                    color: .secondary,
                    icon: "globe",
                    size: .regular
                )
            }
            .buttonStyle(.plain)
            .help("http://localhost:\(port) — no subdomain mapped")
        }
    }
}

/// Which env set a run starts with, beside its checkout in the toolbar.
private struct RunEnvSetLabel: View {
    let projectPath: String
    let envSet: String?
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        let root = store.roots.first { $0.cwd == projectPath }
        let (name, missing): (String?, Bool) = {
            guard let envSet else { return (root.flatMap { $0.envSet($0.activeEnvSetID)?.name }, false) }
            if envSet == RunConfig.noEnvSet { return (nil, false) }
            return (envSet, root?.envSet(named: envSet) == nil)
        }()
        if let name {
            Label(name, systemImage: missing ? "exclamationmark.triangle.fill" : "key.fill")
                .scaledFont(.system(size: 11))
                .foregroundStyle(missing ? Color.orange : Color.secondary)
                .help(missing
                      ? "This project has no \u{201C}\(name)\u{201D} environment: the run gets only its ad hoc variables"
                      : "Starts with the \u{201C}\(name)\u{201D} environment, ad hoc variables on top")
        }
    }
}
