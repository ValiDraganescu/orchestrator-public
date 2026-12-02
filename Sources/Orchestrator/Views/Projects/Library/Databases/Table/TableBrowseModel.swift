import Foundation
import OrchestratorDatabases

/// One table's browse page: the WHERE / ORDER BY typed, the applied query
/// (what the load is keyed on), the page of rows and the selected row.
@MainActor
final class TableBrowseModel: ObservableObject {
    struct Query: Equatable {
        var filter = ""
        var orderBy = ""
        var offset = 0
    }

    let connectionID: UUID
    let schema: String
    let name: String
    static let pageSize = 100

    @Published var whereText = ""
    @Published var orderText = ""
    @Published private(set) var query = Query()
    @Published private(set) var result: StatementResult?
    @Published private(set) var hasNextPage = false
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    @Published private(set) var duration: TimeInterval?
    @Published private(set) var loadNumber = 0
    @Published var selectedRow: Int?

    init(connectionID: UUID, schema: String, name: String) {
        self.connectionID = connectionID
        self.schema = schema
        self.name = name
    }

    func apply(where filter: String, orderBy: String) {
        whereText = filter
        orderText = orderBy
        query = Query(filter: filter, orderBy: orderBy, offset: 0)
    }

    func applyTyped() { apply(where: whereText, orderBy: orderText) }

    func page(_ delta: Int) {
        query.offset = max(0, query.offset + delta * Self.pageSize)
    }

    /// Reads one page (one more row than shown, to know if there is a next)
    /// inside a read-only transaction: whatever WHERE says, nothing writes.
    func load(_ relation: RelationInfo, store: DatabaseExplorerStore) async {
        let sql = TableBrowseQuery.sql(relation, where: query.filter, orderBy: query.orderBy, limit: Self.pageSize + 1, offset: query.offset)
        loading = true
        error = nil
        defer { loading = false }
        do {
            let run = try await store.executeReadOnly(sql, on: connectionID, role: .console, rowLimit: Self.pageSize + 1)
            guard var r = run.statements.last else { return }
            hasNextPage = r.rows.count > Self.pageSize
            if hasNextPage { r.rows.removeLast(r.rows.count - Self.pageSize) }
            r.truncated = false
            result = r
            duration = run.duration
            selectedRow = nil
            loadNumber += 1
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The page's SQL for "Open as SQL in console".
    func consoleSQL(_ relation: RelationInfo) -> String {
        TableBrowseQuery.sql(relation, where: query.filter, orderBy: query.orderBy, limit: Self.pageSize, offset: query.offset)
    }
}
