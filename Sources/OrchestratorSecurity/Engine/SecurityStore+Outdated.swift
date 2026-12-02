import Foundation

// The Outdated view's side of the store: the report (off main), Check now,
// the upgrade brief (Copy for agent) and Upgrade with agent.

extension SecurityStore {
    /// The project's main report joined with the registries' latest releases.
    public func outdated(projectID: UUID, mainCheckout: String) async -> OutdatedReport {
        let db = database
        return await Self.offMain { db.outdatedReport(scope: .checkout(projectID: projectID, checkoutPath: mainCheckout)) }
    }

    /// Ask the registries again for every tracked package of the project.
    public func checkReleases(projectID: UUID, mainCheckout: String) async {
        await engine.checkReleases(scope: .checkout(projectID: projectID, checkoutPath: mainCheckout), force: true)
    }

    /// The brief Copy for agent hands over: a fresh worktree from main,
    /// the upgrades, a pull request back.
    public func upgradeBrief(projectID: UUID, packages: [OutdatedPackage]) -> String {
        let target = mainHeads[projectID].map { FixBrief.Target(head: $0, copied: true) } ?? .newWorktree(branch: "main", remote: "origin")
        return UpgradeBrief.text(packages: packages, target: target)
    }

    /// Upgrade with agent. The agent's session id.
    public func startUpgrade(projectID: UUID, packages: [OutdatedPackage]) async throws -> UUID {
        try await engine.startUpgrade(projectID: projectID, packages: packages)
    }
}
