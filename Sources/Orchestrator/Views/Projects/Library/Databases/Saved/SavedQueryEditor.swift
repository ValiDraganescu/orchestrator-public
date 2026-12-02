import Foundation
import OrchestratorDatabases

/// The edit state of one saved query: the fields as typed (saved back to
/// its file as `.user`), the parameter values, its presets and versions,
/// and the connection it runs on.
@MainActor
final class SavedQueryEditor: ObservableObject {
    @Published private(set) var original: SavedQuery
    @Published var sql: String
    @Published var name: String
    @Published var folder: String
    @Published var details: String
    @Published var values: [String: String?] = [:]
    @Published var presets: [QueryPreset] = []
    @Published var versions: [SavedQueryVersion] = []
    @Published var connectionID: UUID?
    @Published var error: String?
    /// Bumped when the text is replaced from outside (a restore, the file
    /// changed on disk): the editor takes the new text in.
    @Published private(set) var documentVersion = 0
    private var loadedFor: String?

    init(query: SavedQuery) {
        original = query
        sql = query.sql
        name = query.name
        folder = query.folder ?? ""
        details = query.description ?? ""
    }

    var isDirty: Bool {
        sql != original.sql || name != original.name || folder != (original.folder ?? "") || details != (original.description ?? "")
    }

    var isWrite: Bool { !SQLScript.isReadOnly(sql) }

    /// The file changed (an agent edited it, a restore): take it unless
    /// there are unsaved edits.
    func sync(_ query: SavedQuery) {
        guard query != original else { return }
        let dirty = isDirty
        original = query
        guard !dirty else { return }
        sql = query.sql
        name = query.name
        folder = query.folder ?? ""
        details = query.description ?? ""
        documentVersion += 1
    }

    func load(store: DatabaseExplorerStore, projectID: UUID) {
        presets = store.presets(projectID: projectID, queryID: original.id)
        versions = store.versions(of: original.id, projectID: projectID)
        if connectionID == nil {
            connectionID = store.connection(named: original.connectionName, projectID: projectID)?.id
                ?? store.workspace(for: projectID).selectedConnectionID
        }
        loadedFor = original.id
    }

    /// Writes the file; returns the saved query (its id changes when the
    /// name or folder did).
    func save(store: DatabaseExplorerStore, projectID: UUID) -> SavedQuery? {
        var q = original
        q.sql = sql
        q.name = name
        q.folder = folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : folder
        q.description = details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : details
        if let id = connectionID, let c = store.connection(id) { q.connectionName = c.name }
        do {
            let saved = try store.writeQuery(q, projectID: projectID, author: .user)
            error = nil
            original = saved
            versions = store.versions(of: saved.id, projectID: projectID)
            return saved
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func restore(_ version: SavedQueryVersion, store: DatabaseExplorerStore) {
        do {
            try store.restore(version)
            error = nil
            if let fresh = store.savedQuery(original.id, projectID: version.projectID) {
                // A restore is asked for: it replaces any unsaved edits.
                original = fresh
                sql = fresh.sql
                name = fresh.name
                folder = fresh.folder ?? ""
                details = fresh.description ?? ""
                documentVersion += 1
            }
            versions = store.versions(of: original.id, projectID: version.projectID)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func savePreset(named presetName: String, store: DatabaseExplorerStore, projectID: UUID) {
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        presets.removeAll { $0.name == trimmed }
        presets.append(QueryPreset(name: trimmed, values: values))
        store.setPresets(presets, projectID: projectID, queryID: original.id)
    }

    func deletePreset(_ id: UUID, store: DatabaseExplorerStore, projectID: UUID) {
        presets.removeAll { $0.id == id }
        store.setPresets(presets, projectID: projectID, queryID: original.id)
    }
}
