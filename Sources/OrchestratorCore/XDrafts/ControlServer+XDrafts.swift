import Foundation
import OrchestratorShared

extension ControlServer {
    /// Route an `x_*draft*` command to `XDraftCommands`, with the caller
    /// resolved: the agent's `name:<8hex>` address (from `from_session_id`,
    /// which `orc mcp` stamps) and the project root that relative media
    /// paths are taken against.
    @MainActor
    func xDraftCommand(_ req: Request, connection: ClientConnection) async throws -> AnyCodable? {
        guard let drafts = xDraftStore else {
            throw CommandError("X drafts unavailable — couldn't open xdrafts.sqlite (see the app log)")
        }
        let root = store.findRoot(connection.projectID)
        var creator = XDraftCreator()
        creator.projectID = root?.id.uuidString
        creator.projectName = root.map { URL(fileURLWithPath: $0.cwd).lastPathComponent }
        var projectRoot = root?.cwd
        if let sid = req.args?["from_session_id"]?.string.flatMap(UUID.init(uuidString:)),
           let session = store.findSession(sid) {
            creator.address = Self.managerAddress(title: session.displayTitle, sessionID: session.id)
            creator.agentTitle = session.displayTitle
            creator.sessionID = session.id.uuidString
            // A worktree agent's relative paths are relative to its checkout.
            if let cwd = session.cwd, !cwd.isEmpty { projectRoot = cwd }
        }
        return try await XDraftCommands.execute(req.cmd, args: req.args,
                                                caller: .init(creator: creator, projectRoot: projectRoot),
                                                store: drafts)
    }
}
