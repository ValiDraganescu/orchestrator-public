import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Servers tab — every web server configured with a localhost domain
/// (parsed from `~/.local/dev-certs`), with a live listener probe per
/// backend port, the reverse-proxy's health, and the two actions the
/// MCP tools already expose (start the proxy, add a domain) surfaced
/// as buttons. Both actions spawn a terminal in the current project —
/// the setup script needs sudo, and the user answers that prompt in
/// the spawned terminal, never in a GUI modal.
struct WebServersScreen: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @StateObject private var model = WebServersModel()
    @StateObject private var proxyMonitor = LocalProxyMonitor()
    @State private var showAddSheet = false

    var body: some View {
        // Content only while the tab shows; the models and handlers here stay.
        WhileShown {
            VStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
        }
        .onAppear { setActive(state.currentTab == .servers) }
        .onChange(of: state.currentTab) { _, tab in
            setActive(tab == .servers)
        }
        // Sheet on the stable screen root, never on a row — see
        // CLAUDE.md "Sheet hoisting".
        .sheet(isPresented: $showAddSheet) {
            AddLocalhostDomainSheet(
                canSpawn: spawnRoot != nil,
                onCreate: { label, target in
                    createDomain(label: label, target: target)
                },
                onDismiss: { showAddSheet = false }
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.servers.isEmpty {
            EmptyState(
                icon: "globe",
                iconSize: 48,
                iconColor: Color.secondary.opacity(0.5),
                title: "No localhost domains configured",
                message: "Map an https://<name>.localhost domain to a local dev-server port. The setup runs in a terminal (first-time setup asks for sudo).",
                actions: {
                    Button("Add Domain…") { showAddSheet = true }
                        .disabled(spawnRoot == nil)
                        .help(spawnRoot == nil ? "Open a project first — the setup command runs in a project terminal." : "")
                }
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
                    SectionHeader(
                        title: "Web Servers",
                        count: model.servers.count,
                        hint: "https://<name>.localhost domains served by the local \(model.proxy) proxy from ~/.local/dev-certs",
                        trailing: {
                            RefreshButton(isRefreshing: model.isRefreshing) {
                                model.refreshNow()
                                proxyMonitor.checkNow()
                            }
                        }
                    )
                    Card {
                        ForEach(model.servers) { server in
                            WebServerRow(server: server, proxyState: proxyMonitor.status)
                        }
                    }
                }
                .padding(AppShellTokens.paddingXXL)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var footer: some View {
        StatusFooter(
            dotColor: footerDot,
            label: footerLabel,
            detail: footerDetail,
            actions: {
                if proxyMonitor.status == .stopped, LocalProxyMonitor.launchDaemonPlistExists() {
                    Button("Start Proxy") { startProxy() }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                        .disabled(spawnRoot == nil)
                        .help(spawnRoot == nil
                              ? "Open a project first — the start command runs in a project terminal."
                              : "Load the LaunchDaemon in a terminal (asks for sudo).")
                }
                Button("Add Domain…") { showAddSheet = true }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(spawnRoot == nil)
                    .help(spawnRoot == nil ? "Open a project first — the setup command runs in a project terminal." : "")
            }
        )
    }

    private var footerDot: Color {
        switch proxyMonitor.status {
        case .running: return AppShellTokens.successDot
        case .stopped: return AppShellTokens.dangerDot
        case .notConfigured, .unknown: return AppShellTokens.mutedDot
        }
    }

    private var footerLabel: String {
        switch proxyMonitor.status {
        case .running: return "Proxy running"
        case .stopped: return "Proxy stopped"
        case .notConfigured: return "No proxy configured"
        case .unknown: return "Checking proxy…"
        }
    }

    private var footerDetail: String? {
        switch proxyMonitor.status {
        case .running: return "\(model.proxy) on port 443"
        case .stopped: return "domains resolve but connections will be refused"
        case .notConfigured, .unknown: return nil
        }
    }

    private func setActive(_ active: Bool) {
        if active {
            model.start()
            proxyMonitor.start()
        } else {
            model.stop()
            proxyMonitor.stop()
        }
    }

    // MARK: - Terminal-spawning actions

    /// Where a spawned setup terminal lands: the selected project,
    /// falling back to the first open one. Nil disables both actions.
    private var spawnRoot: RootProject? {
        if let id = state.selectedRootID, let root = store.findRoot(id) {
            return root
        }
        return store.roots.first
    }

    private func startProxy() {
        spawnTerminal(
            title: "local-https-proxy: start",
            command: LocalProxyMonitor.buildStartCommand()
        )
        // Re-probe shortly after so the footer flips to green as soon
        // as caddy binds 443.
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(3)) {
            proxyMonitor.checkNow()
        }
    }

    /// Same command line `create_localhost_subdomain` feeds its spawned
    /// terminal (ControlServer.createLocalhostSubdomain) — the script
    /// owns all writes to ~/.local/dev-certs.
    private func createDomain(label: String, target: String) {
        guard let scriptPath = LocalhostSubdomains.scriptPath() else { return }
        let q = { (s: String) -> String in
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        spawnTerminal(
            title: "localhost-subdomain: \(label)",
            command: "\(q(scriptPath)) \(q("https://\(label).localhost")) \(q(target))"
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(3)) {
            model.refreshNow()
            proxyMonitor.checkNow()
        }
    }

    /// Spawn a child terminal in `spawnRoot`, feed it `command`, and
    /// switch to the Projects tab with the new terminal selected so the
    /// user lands where the sudo prompt is. The 250ms delay matches the
    /// PTY-readiness ramp used by ControlServer and LocalProxyMonitor.
    private func spawnTerminal(title: String, command: String) {
        guard let root = spawnRoot else { return }
        let session = store.addChild(ofRoot: root, autoSelect: false)
        session.setCustomTitle(title)
        store.scheduleSave()
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak session] in
            session?.view?.send(txt: command + "\n")
        }
        state.selectRoot(root.id, store: store)
        state.selectTerminalSession(session.id)
        state.currentTab = .projects
    }
}

/// One configured server: domain → target, backend liveness, open/copy.
private struct WebServerRow: View {
    let server: WebServersModel.Server
    let proxyState: LocalProxyMonitor.Status

    private var url: String { server.mapping.url }
    private var proxyDown: Bool { proxyState == .stopped }

    var body: some View {
        KeyValueRow(
            icon: proxyDown ? "exclamationmark.shield" : "globe",
            iconColor: proxyDown ? .orange : .accentColor,
            label: "→ \(server.mapping.target)",
            value: url,
            trailing: {
                HStack(spacing: AppShellTokens.paddingM) {
                    backendChip
                    IconButton(
                        symbol: "doc.on.doc",
                        help: "Copy \(url)"
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url, forType: .string)
                    }
                    IconButton(
                        symbol: "arrow.up.right.square",
                        help: proxyDown
                            ? "\(url) — proxy is stopped, connection will be refused"
                            : "Open \(url)"
                    ) {
                        if let u = URL(string: url) {
                            NSWorkspace.shared.open(u)
                        }
                    }
                }
            }
        )
    }

    @ViewBuilder
    private var backendChip: some View {
        switch server.backendUp {
        case .some(true):
            Chip(label: "listening", color: .green, icon: "circle.fill", size: .compact)
                .help("A process is listening on \(server.mapping.target)")
        case .some(false):
            Chip(label: "no listener", color: .orange, icon: "moon.zzz", size: .compact)
                .help("Nothing is listening on \(server.mapping.target) — start the dev server")
        case .none:
            Chip(label: "unknown", color: .secondary, icon: "questionmark", size: .compact)
                .help("Couldn't parse a port from \(server.mapping.target)")
        }
    }
}
