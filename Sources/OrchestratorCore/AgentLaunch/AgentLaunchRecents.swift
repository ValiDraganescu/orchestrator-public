import Combine
import Foundation

/// The last few distinct agent configurations started from the app, most
/// recent first: the "+" menu's Recent rows, and what a quick start (an
/// engine tile, New Claude Here) uses.
public enum AgentLaunchRecents {
    public static let limit = 3

    /// `list` with `config` in front: an equal config already in it moves
    /// there, and the list keeps `limit` entries.
    public static func recording(_ config: AgentLaunchConfig, into list: [AgentLaunchConfig],
                                 limit: Int = limit) -> [AgentLaunchConfig] {
        let entry = config.normalized
        var out = [entry]
        for other in list where other.normalized != entry && !out.contains(other.normalized) {
            out.append(other.normalized)
        }
        return Array(out.prefix(max(0, limit)))
    }

    /// What a one-click start on `engine` uses: the most recent plain
    /// (no agent file) configuration on it, else the engine's defaults.
    public static func quickStart(_ engine: AgentEngine, recents: [AgentLaunchConfig]) -> AgentLaunchConfig {
        recents.first { $0.engine == engine && $0.agent == nil } ?? AgentLaunchCatalog.defaults(engine)
    }

    /// Stored form: a JSON array. An entry that doesn't decode (an engine
    /// this build doesn't know) is skipped, not the whole list.
    public static func encode(_ list: [AgentLaunchConfig]) -> Data? {
        try? JSONEncoder().encode(list)
    }

    public static func decode(_ data: Data?) -> [AgentLaunchConfig] {
        guard let data, let items = try? JSONDecoder().decode([Lossy].self, from: data) else { return [] }
        return items.compactMap(\.value).map(\.normalized)
    }

    private struct Lossy: Decodable {
        let value: AgentLaunchConfig?
        init(from decoder: Decoder) throws {
            value = try? AgentLaunchConfig(from: decoder)
        }
    }
}

/// App-wide recents, kept in `UserDefaults` (per bundle, so the Lab and
/// the test app keep their own), like the other small UI preferences.
@MainActor
public final class AgentLaunchRecentsStore: ObservableObject {
    public static let shared = AgentLaunchRecentsStore()
    static let key = "agentLaunch.recents"

    @Published public private(set) var recents: [AgentLaunchConfig]
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        recents = AgentLaunchRecents.decode(defaults.data(forKey: Self.key))
    }

    public func record(_ config: AgentLaunchConfig) {
        let next = AgentLaunchRecents.recording(config, into: recents)
        guard next != recents else { return }
        recents = next
        if let data = AgentLaunchRecents.encode(next) { defaults.set(data, forKey: Self.key) }
    }

    public func quickStart(_ engine: AgentEngine) -> AgentLaunchConfig {
        AgentLaunchRecents.quickStart(engine, recents: recents)
    }
}
