import Combine
import Foundation
import OrchestratorCore

/// What a terminal's tab says about the homework check (D13): whether the book symbol shows,
/// its tooltip, and the line under Automatic in the Homework Check menu. Pure: made from the
/// terminal's override (read on main from the session) and its ownership (read off main by
/// `HomeworkTabStates`).
public struct HomeworkTabState: Equatable, Sendable {
    public var isOn: Bool
    /// The symbol's tooltip: "Homework check: on while homework-check is in Design."
    public var reason: String
    /// Under Automatic: "On: owns homework-check, in Design".
    public var automaticLine: String

    public init(override: HomeworkCheckOverride, ownership: HomeworkPhase.Ownership?) {
        isOn = HomeworkPhase.state(override: override, ownership: ownership) != .off
        automaticLine = Self.automaticLine(ownership)
        switch override {
        case .off:
            reason = "Homework check: off for this terminal."
        case .alwaysOn:
            reason = "Homework check: always on for this terminal."
        case .automatic:
            if let ownership, ownership.investigating {
                reason = "Homework check: on while \(ownership.feature) is in \(ownership.phase ?? "Discovery")."
            } else {
                reason = "Homework check: " + automaticLine.replacingOccurrences(of: "Off: ", with: "off, ") + "."
            }
        }
    }

    private static func automaticLine(_ ownership: HomeworkPhase.Ownership?) -> String {
        guard let ownership else { return "Off: owns no feature in Discovery, Design or Approval" }
        if ownership.investigating { return "On: owns \(ownership.feature), in \(ownership.phase ?? "Discovery")" }
        guard let phase = ownership.phase else { return "Off: \(ownership.feature) has no status" }
        return "Off: \(ownership.feature) is in \(phase)"
    }
}

/// Which terminal owns which feature in which phase, per project, for the tab symbol and the
/// menu (D13). The app's one instance is `ProjectDocsWiring.homeworkTabs`.
///
/// Reading the owners file and `feature.md` is file IO, so it runs on a global queue, never in
/// a view body. It reads again when a project's docs revision moves (any change under the docs
/// folder, a docs folder that becomes ready) and on `FeatureOwners.didChange` (a claim). The
/// override is not part of it: the tab reads it from the session it observes and combines the
/// two with `state(of:override:)`, a dictionary lookup, so Off or Always On shows at once.
@MainActor
public final class HomeworkTabStates: ObservableObject {
    /// By project, then terminal. Published only when a project's map changed.
    @Published public private(set) var owners: [UUID: [UUID: HomeworkPhase.Ownership]] = [:]

    private let featureOwners: FeatureOwners
    private weak var docs: ProjectDocsStore?
    private var seen: [UUID: (revision: Int, docs: URL?)] = [:]
    private var loads: [UUID: Int] = [:]
    private var subscriptions: Set<AnyCancellable> = []
    private var ownersChange: NSObjectProtocol?

    /// Follows `docs`: every project it knows, as its revision moves, and every claim.
    public init(docs: ProjectDocsStore, owners: FeatureOwners = FeatureOwners()) {
        featureOwners = owners
        self.docs = docs
        ownersChange = NotificationCenter.default.addObserver(forName: FeatureOwners.didChange, object: nil, queue: nil) { [weak self] note in
            guard let project = note.object as? UUID else { return }
            Task { @MainActor in self?.refresh(project) }
        }
        docs.$revisions.combineLatest(docs.$states)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] revisions, states in
                MainActor.assumeIsolated {
                    for project in Set(revisions.keys).union(states.keys) {
                        self?.noteRevision(revisions[project] ?? 0, of: project)
                    }
                }
            }
            .store(in: &subscriptions)
    }

    /// The project's ready docs folder; nil when it has none.
    private func docsFolder(_ project: UUID) -> URL? {
        guard case .ready(let url)? = docs?.state(of: project) else { return nil }
        return url
    }

    deinit {
        if let ownersChange { NotificationCenter.default.removeObserver(ownersChange) }
    }

    /// The tab's state: a lookup, safe in a view body.
    public func state(of terminal: UUID, project: UUID, override: HomeworkCheckOverride) -> HomeworkTabState {
        HomeworkTabState(override: override, ownership: owners[project]?[terminal])
    }

    /// Reads the project's owners again, off main, unless its revision and folder are the ones
    /// already read.
    private func noteRevision(_ revision: Int, of project: UUID) {
        let docs = docsFolder(project)
        if let last = seen[project], last.revision == revision, last.docs == docs { return }
        seen[project] = (revision, docs)
        refresh(project)
    }

    /// Reads the project's owners and their features' status off main and publishes the result.
    private func refresh(_ project: UUID) {
        let docs = docsFolder(project)
        loads[project, default: 0] += 1
        let load = loads[project] ?? 0
        let featureOwners = featureOwners
        Task.detached(priority: .utility) { [weak self] in
            let map = docs.map { HomeworkPhase.ownership(project: project, owners: featureOwners, docs: $0) } ?? [:]
            await self?.publish(map, for: project, load: load)
        }
    }

    private func publish(_ map: [UUID: HomeworkPhase.Ownership], for project: UUID, load: Int) {
        // A later read of the same project owns the answer.
        guard loads[project] == load else { return }
        if (owners[project] ?? [:]) != map { owners[project] = map.isEmpty ? nil : map }
    }
}
