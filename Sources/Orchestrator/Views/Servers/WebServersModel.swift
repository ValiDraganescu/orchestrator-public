import Foundation
import OrchestratorCore

/// State for the Servers tab: the parsed `~/.local/dev-certs` proxy
/// config plus a liveness probe per mapped backend port. Polls on a
/// 5s cadence while the tab is frontmost (the screen starts/stops the
/// model on tab switches so a hidden-but-mounted tab doesn't probe
/// forever — the ZStack in `ContentView` keeps every tab alive).
@MainActor
final class WebServersModel: ObservableObject {
    struct Server: Identifiable {
        let mapping: LocalhostSubdomains.Mapping
        /// Whether something is listening on the mapped backend port.
        /// Nil when the target string carried no parseable port.
        let backendUp: Bool?
        var id: String { mapping.subdomain }
    }

    /// "caddy" / "nginx" / "none" — whichever config file exists.
    @Published private(set) var proxy: String = "none"
    @Published private(set) var servers: [Server] = []
    @Published private(set) var isRefreshing = false

    private var pollTask: Task<Void, Never>?
    private let pollInterval: TimeInterval = 5

    func start() {
        stop()
        pollTask = Task { @MainActor [weak self] in
            self?.refreshNow()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64((self?.pollInterval ?? 5) * 1_000_000_000))
                self?.refreshNow()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// One-shot re-read + probe. File parsing and the TCP connects run
    /// off the main thread; results publish back on the main actor.
    func refreshNow() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task.detached(priority: .utility) {
            let (proxy, mappings) = LocalhostSubdomains.listMappings()
            let probed: [(LocalhostSubdomains.Mapping, Bool?)] = mappings.map { m in
                (m, m.port.map { LocalProxyMonitor.isPortListening($0) })
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.proxy = proxy
                self.servers = probed
                    .map { Server(mapping: $0.0, backendUp: $0.1) }
                    .sorted { $0.mapping.subdomain < $1.mapping.subdomain }
                self.isRefreshing = false
            }
        }
    }
}
