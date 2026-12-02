import AppKit
import OrchestratorProjectDocs
import SwiftUI

/// What a feature, a knowledge document or an issue drops into a terminal when its row is
/// dragged there: its name and the absolute path of its file, as text the operator goes on
/// typing after ("read feature “Homework check” (/…/feature.md) and …"). The terminal pastes
/// dragged text as it is (`TerminalHostView.performDragOperation`); the path is what lets the
/// agent open it, from any worktree, and what the homework check reads.
enum DocsReference {
    static func feature(_ feature: Feature) -> String {
        "feature “\(feature.title)” (\(feature.folder.appendingPathComponent("feature.md").path))"
    }

    static func knowledge(title: String, slug: String, docs: URL) -> String {
        "knowledge document “\(title)” (\(KnowledgeBase(docs: docs).folder.appendingPathComponent(slug + ".md").path))"
    }

    static func issue(id: String, title: String, docs: URL) -> String {
        "issue \(id) “\(title)” (\(IssueTracker(docs: docs).folder.appendingPathComponent(IssueTracker.threadsFile).path)#\(id.lowercased()))"
    }
}

extension View {
    /// Lets the view be dragged into a terminal as `reference` (plain text).
    func docsReferenceDrag(_ reference: String) -> some View {
        onDrag { NSItemProvider(object: reference as NSString) }
    }
}
