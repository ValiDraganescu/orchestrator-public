import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The Knowledge page's left column: the search field, the Problems row with its count, then
/// the documents by area (each area folds) or, while searching, the ranked results.
struct KnowledgeSideList: View {
    static let width: CGFloat = 272

    @ObservedObject var navigation: ProjectDocsNavigation
    let snapshot: KnowledgeSnapshot?
    /// The docs folder, for the path a dragged row carries.
    let docs: URL
    /// The search results; nil shows the areas.
    let hits: [KnowledgeSnapshot.Row]?

    private var searching: Bool {
        !navigation.knowledgeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchBar(placeholder: "Search the knowledge base", text: $navigation.knowledgeQuery)
                .padding(.horizontal, AppShellTokens.paddingM)
                .padding(.top, AppShellTokens.paddingM)
            if let snapshot {
                KnowledgeProblemsRow(problems: snapshot.problems.count, warnings: snapshot.warnings.count,
                                     isSelected: navigation.showsKnowledgeProblems) {
                    navigation.toggleKnowledgeProblems()
                }
                .padding(.horizontal, AppShellTokens.paddingM)
                .padding(.top, AppShellTokens.paddingS)
            }
            KnowledgeAnalyticsSideRow(isSelected: navigation.showsKnowledgeAnalytics) {
                navigation.toggleKnowledgeAnalytics()
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            Divider().opacity(0.6)
            list
        }
        .frame(width: Self.width)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    @ViewBuilder
    private var list: some View {
        if let snapshot {
            let rows = searching ? (hits ?? []) : snapshot.rows(collapsed: navigation.collapsedKnowledgeAreas)
            if searching, hits == nil {
                DocsHint(text: "Searching…")
            } else if rows.isEmpty {
                DocsHint(text: searching ? "Nothing matches every word." : "No documents yet.")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(rows) { row in
                                self.row(row)
                            }
                        }
                        .padding(AppShellTokens.paddingM)
                    }
                    .onChange(of: navigation.knowledgeSlug, initial: true) { _, slug in
                        // A document opened by a link: its area unfolds and its row comes into view.
                        guard let slug, let document = snapshot.document(slug) else { return }
                        let area = KnowledgeSnapshot.area(of: document)
                        if navigation.collapsedKnowledgeAreas.contains(area) { navigation.collapsedKnowledgeAreas.remove(area) }
                        proxy.scrollTo("doc:" + slug)
                    }
                }
            }
        } else {
            DocsHint(text: "Reading…")
        }
    }

    @ViewBuilder
    private func row(_ row: KnowledgeSnapshot.Row) -> some View {
        let selected = !navigation.showsKnowledgeProblems && !navigation.showsKnowledgeAnalytics
        switch row {
        case .area(let name, let count, let isOpen):
            KnowledgeAreaRow(name: name, count: count, isOpen: isOpen) {
                if isOpen { navigation.collapsedKnowledgeAreas.insert(name) } else { navigation.collapsedKnowledgeAreas.remove(name) }
            }
        case .document(let slug, let title, let problems):
            KnowledgeDocumentRow(title: title, problems: problems, isSelected: selected && slug == navigation.knowledgeSlug) { open(slug) }
                .docsReferenceDrag(DocsReference.knowledge(title: title, slug: slug, docs: docs))
        case .hit(let slug, let title, let area, let line):
            KnowledgeHitRow(title: title, area: area, line: line, isSelected: selected && slug == navigation.knowledgeSlug) { open(slug) }
                .docsReferenceDrag(DocsReference.knowledge(title: title, slug: slug, docs: docs))
        }
    }

    private func open(_ slug: String) {
        navigation.showKnowledge(document: slug)
    }
}

/// "Problems", with how many things `check` wants fixed and how many it only advises.
private struct KnowledgeProblemsRow: View {
    let problems: Int
    let warnings: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: problems > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .scaledFont(.system(size: 11, weight: .medium))
                    .foregroundStyle(problems > 0 ? AppShellTokens.warningDot : AppShellTokens.secondaryInk)
                Text("Problems")
                    .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                Spacer(minLength: AppShellTokens.paddingS)
                if problems > 0 {
                    Chip(label: "\(problems)", color: .red)
                        .help("\(problems) to fix")
                }
                if warnings > 0 {
                    Chip(label: "\(warnings)", color: .orange)
                        .help("\(warnings) warning\(warnings == 1 ? "" : "s")")
                }
                if problems == 0, warnings == 0 {
                    Text("none")
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                }
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("What the knowledge base check found")
    }
}

private struct KnowledgeAreaRow: View {
    let name: String
    let count: Int
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .scaledFont(.system(size: 8, weight: .bold))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .frame(width: 10)
                Text(name)
                    .scaledFont(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
                Spacer(minLength: AppShellTokens.paddingS)
                Text("\(count)")
                    .scaledFont(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(AppShellTokens.tertiaryInk)
            }
            .padding(.horizontal, AppShellTokens.paddingS)
            .padding(.top, AppShellTokens.paddingM)
            .padding(.bottom, AppShellTokens.paddingXS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOpen ? "Fold \(name)" : "Show the \(count) documents of \(name)")
    }
}

private struct KnowledgeDocumentRow: View {
    let title: String
    let problems: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppShellTokens.paddingS) {
                Text(title)
                    .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if problems > 0 {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .scaledFont(.system(size: 9))
                        .foregroundStyle(AppShellTokens.warningDot)
                        .help("\(problems) problem\(problems == 1 ? "" : "s")")
                }
            }
            .padding(.leading, AppShellTokens.paddingXL + 2)
            .padding(.trailing, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One search result: the title, its area, and the line that holds the most of the words.
private struct KnowledgeHitRow: View {
    let title: String
    let area: String
    let line: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingS) {
                    Text(title)
                        .scaledFont(.system(size: 12, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Text(area)
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                if !line.isEmpty {
                    Text(line)
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
