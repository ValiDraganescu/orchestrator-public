import Foundation
import OrchestratorShared

/// Which projects may use which Passwords entries ("Shared with projects"),
/// persisted at `<App Support>/vault-shares.json` as entry id → project
/// ids. Ids only, no titles or values. Mac-only: kept out of the vault so
/// the phone sync never carries (or overwrites) it. An env set variable can
/// link to an entry only while it is shared with the set's project
/// (`TerminalStore.refreshVaultLinkedVars`).
@MainActor
public final class VaultShares: ObservableObject {
    public static let shared = VaultShares()

    @Published public private(set) var projectsByEntry: [String: Set<UUID>] = [:]

    private let fileURL: URL
    /// Set when the file existed but could not be decoded: saves are then
    /// refused so a schema slip can't wipe every share.
    private var loadFailed = false

    public init(fileURL: URL = URL(fileURLWithPath: LogPath.dir()).deletingLastPathComponent()
                    .appendingPathComponent("vault-shares.json")) {
        self.fileURL = fileURL
        load()
    }

    public func projects(sharing entryID: String) -> Set<UUID> {
        projectsByEntry[entryID] ?? []
    }

    public func entries(sharedWith projectID: UUID) -> Set<String> {
        Set(projectsByEntry.compactMap { $0.value.contains(projectID) ? $0.key : nil })
    }

    public func isShared(_ entryID: String, with projectID: UUID) -> Bool {
        projectsByEntry[entryID]?.contains(projectID) == true
    }

    /// Every entry shared with at least one project.
    public var sharedEntryIDs: Set<String> { Set(projectsByEntry.keys) }

    public func setShared(_ shared: Bool, entryID: String, projectID: UUID) {
        var projects = projectsByEntry[entryID] ?? []
        if shared { projects.insert(projectID) } else { projects.remove(projectID) }
        guard projects != (projectsByEntry[entryID] ?? []) else { return }
        projectsByEntry[entryID] = projects.isEmpty ? nil : projects
        save()
    }

    // MARK: File

    private struct File: Codable {
        var version = 1
        var entries: [String: [UUID]]
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            loadFailed = true
            Log.info("VaultShares: \(fileURL.path) is unreadable; shares are read-only this run")
            return
        }
        projectsByEntry = file.entries.compactMapValues { $0.isEmpty ? nil : Set($0) }
    }

    private func save() {
        guard !loadFailed else { return }
        let file = File(entries: projectsByEntry.mapValues { $0.sorted { $0.uuidString < $1.uuidString } })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(file) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
