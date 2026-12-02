import Foundation
import OrchestratorCore

/// When a terminal is checked (D2 of `features/homework-check/decisions.md`): Always On, or
/// (Automatic) it owns a feature whose `**Status**` starts with `Discovery`, `Design` or `Approval`
/// (D18: the design is still being revised while it waits for the user), read
/// from `feature.md` at check time. Off is never checked (the app answers before asking here).
public enum HomeworkPhase {
    public enum State: Equatable, Sendable {
        case off
        /// `feature`: the feature it is on for (nil: Always On with no feature in an
        /// investigation phase); `phase`: the status's first word (`Design`).
        case on(feature: String?, phase: String?)
    }

    /// What a terminal owns, as far as the check cares: the feature that decides, and the first
    /// word of its status. A terminal that owns a feature in a checked phase has that one (the
    /// first by id); otherwise its first owned feature, whatever its status.
    public struct Ownership: Equatable, Sendable {
        public var feature: String
        /// `Design`, `Building`; nil when the feature has no `**Status**` line.
        public var phase: String?
        /// `phase` is one the check runs in.
        public var investigating: Bool

        public init(feature: String, phase: String?, investigating: Bool) {
            self.feature = feature
            self.phase = phase
            self.investigating = investigating
        }
    }

    /// The statuses the check runs in, as the status line's first word.
    public static let checkedPhases = ["discovery", "design", "approval"]

    /// Reads the owners file and the owned features' `feature.md`: call off main.
    public static func state(override: HomeworkCheckOverride, project: UUID, terminal: UUID,
                             owners: FeatureOwners, docs: URL?) -> State {
        guard override != .off else { return .off }
        let owned = docs.flatMap { ownership(project: project, owners: owners, docs: $0)[terminal] }
        return state(override: override, ownership: owned)
    }

    /// The rule itself, over what was read: no file IO.
    public static func state(override: HomeworkCheckOverride, ownership: Ownership?) -> State {
        guard override != .off else { return .off }
        if let ownership, ownership.investigating { return .on(feature: ownership.feature, phase: ownership.phase) }
        return override == .alwaysOn ? .on(feature: nil, phase: nil) : .off
    }

    /// Every owning terminal of the project and what decides for it. Reads the owners file and
    /// each owned feature's `feature.md` once: call off main.
    public static func ownership(project: UUID, owners: FeatureOwners, docs: URL) -> [UUID: Ownership] {
        let catalog = FeatureCatalog(docs: docs)
        var out: [UUID: Ownership] = [:]
        for (feature, terminal) in owners.all(project: project).sorted(by: { $0.key < $1.key }) {
            let word = catalog.feature(feature).map { firstWord($0.status) }
            let investigating = word.map { checkedPhases.contains($0.lowercased()) } ?? false
            guard out[terminal].map({ !$0.investigating && investigating }) ?? true else { continue }
            out[terminal] = Ownership(feature: feature, phase: word.flatMap { $0.isEmpty ? nil : $0 }, investigating: investigating)
        }
        return out
    }

    /// `Design: the screens wait for review` → `Design`; nil when the status is not a checked phase.
    static func phase(of status: String) -> String? {
        let word = firstWord(status)
        return checkedPhases.contains(word.lowercased()) ? word : nil
    }

    private static func firstWord(_ status: String) -> String { String(status.prefix { $0.isLetter }) }
}
