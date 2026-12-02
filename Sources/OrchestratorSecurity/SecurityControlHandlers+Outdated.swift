import Foundation
import OrchestratorCore
import OrchestratorShared

// `cve_outdated`: the main branch's tracked dependencies (direct ones and
// SwiftPM pins) that are behind their newest stable release, compact like
// the finding rows. Read from the stored registry answers; `refresh` asks
// the registries again first.

extension SecurityControlHandlers {
    static let defaultOutdatedLimit = 40

    @MainActor
    static func outdated(_ req: Request, _ ctx: CommandContext, database: SecurityDatabase, hooks: SecurityHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        guard let main = hooks.projectCheckouts(ctx.projectID).first.map(normalize) else {
            throw CommandError("this project has no checkout")
        }
        let scope = InventoryScope.checkout(projectID: ctx.projectID, checkoutPath: main)
        if args["refresh"]?.bool == true, let check = hooks.checkReleases { await check(scope) }
        let kind = args["kind"]?.string.flatMap { UpdateKind(rawValue: $0.lowercased()) }
        let package = args["package"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let limit = min(max(intArg(args["limit"]) ?? defaultOutdatedLimit, 1), maxFindingLimit)
        let report = await Task.detached { database.outdatedReport(scope: scope) }.value

        var rows = report.packages
        if let kind { rows = rows.filter { $0.kind == kind } }
        if let package, !package.isEmpty { rows = rows.filter { $0.name.lowercased().contains(package) } }
        var out: [String: Any] = [
            "count": rows.count,
            "tracked": report.tracked,
            "counts": ["major": report.count(.major), "minor": report.count(.minor), "patch": report.count(.patch)],
            "packages": rows.prefix(limit).map(outdatedRow),
        ]
        if rows.count > limit {
            let rest = rows.dropFirst(limit)
            out["more"] = "\(rest.count) more (\(rest.filter { $0.kind == .major }.count) major); narrow with kind or package"
        }
        if report.unknown > 0 { out["unknown"] = report.unknown }
        if let at = report.checkedAt { out["checked"] = iso(at) }
        if !report.errors.isEmpty { out["errors"] = report.errors }
        if let head = database.mainHead(projectID: ctx.projectID) {
            var m = head.sha == nil ? "\(main) (working tree, no git)" : head.ref
            if let sha = head.scannedSHA ?? head.sha { m += " @ \(sha.prefix(8))" }
            out["main"] = m
        }
        if report.tracked == 0 {
            out["message"] = "no tracked dependencies: the main branch has not been scanned, or none of its lockfiles is npm, PyPI, crates.io, Go, RubyGems, Packagist or SwiftPM"
        }
        return AnyCodable(out)
    }

    /// `{name, ecosystem, installed, latest, kind, source, released?, moved_to?, vulns?, transitive?}`.
    static func outdatedRow(_ p: OutdatedPackage) -> [String: Any] {
        var r: [String: Any] = [
            "name": p.name, "ecosystem": p.ecosystem.rawValue, "installed": p.installed, "latest": p.latest,
            "kind": p.kind.rawValue, "source": p.sources.joined(separator: ", "),
        ]
        if let at = p.publishedAt { r["released"] = iso(at) }
        if let moved = p.movedTo { r["moved_to"] = moved }
        if p.openFindings > 0 { r["vulns"] = p.openFindings }
        if !p.direct { r["transitive"] = true }
        return r
    }
}
