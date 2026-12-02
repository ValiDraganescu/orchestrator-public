import Foundation

/// Merges a run's findings into what a project already has: keeps
/// first-seen dates and set-aside decisions, marks what is new since the
/// previous capture and what wasn't seen again (`.gone`), and joins the
/// `seenOn` labels of the same finding across the project's connections.
enum FindingsLedger {
    enum Scope {
        /// A capture's analysis. `final`: the last one of the capture, so
        /// what it didn't produce is gone. `hasPrevious`: the connection
        /// has an earlier finished capture to be new against (the first
        /// capture marks nothing new).
        case capture(id: UUID, final: Bool, hasPrevious: Bool)
        /// Structural checks: may only mark structural findings gone.
        case structural
    }

    /// The records to store: the produced ones merged, plus existing ones
    /// that changed (gone, or their `seenOn` joined).
    static func merge(produced: [DatabaseFinding], existing: [DatabaseFinding], connectionID: UUID, scope: Scope,
                      now: Date = Date()) -> [DatabaseFinding] {
        let mine = Dictionary(existing.filter { $0.connectionID == connectionID }.map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        let hadAny = !mine.isEmpty
        var changed: [String: DatabaseFinding] = [:]

        for var f in produced {
            let old = mine[f.id]
            if let old {
                f.firstSeen = old.firstSeen
                if old.status == .setAside {
                    f.status = .setAside
                    f.asideReason = old.asideReason
                }
            }
            f.lastSeen = now
            switch scope {
            case .capture(let id, _, let hasPrevious):
                f.isNew = hasPrevious && (old == nil || old?.status == .gone || (old?.captureID == id && old?.isNew == true))
            case .structural:
                f.isNew = hadAny && (old == nil || old?.status == .gone)
            }
            changed[f.id] = f
        }

        let markGone: (DatabaseFinding) -> Bool
        switch scope {
        case .capture(_, let final, _):
            markGone = { _ in final }
        case .structural:
            markGone = { f in FindingsAnalysis.structuralPrefixes.contains { f.id.hasPrefix($0) } }
        }
        for old in mine.values where changed[old.id] == nil && old.status == .open && markGone(old) {
            var gone = old
            gone.status = .gone
            gone.isNew = false
            changed[old.id] = gone
        }

        // seenOn: this connection's label, then every other connection of
        // the project that has the same finding open.
        var result = Array(changed.values)
        var others: [String: DatabaseFinding] = [:]
        for i in result.indices {
            let id = result[i].id
            let own = result[i].seenOn.first ?? ""
            let alive = result[i].status != .gone
            var labels = [own]
            for var other in existing where other.id == id && other.connectionID != connectionID && other.status != .gone {
                for label in other.seenOn where !labels.contains(label) { labels.append(label) }
                // The other connection's record learns about this one (or
                // forgets it when it is gone here).
                let had = other.seenOn.contains(own)
                if alive, !had { other.seenOn.append(own) }
                if !alive, had, other.seenOn.first != own { other.seenOn.removeAll { $0 == own } }
                if had != other.seenOn.contains(own) { others[other.connectionID.uuidString + id] = other }
            }
            result[i].seenOn = alive ? labels : [own]
        }
        return (result + others.values).sorted { ($0.connectionID.uuidString, $0.id) < ($1.connectionID.uuidString, $1.id) }
    }
}
