import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The tab on show: a Markdown file, how it works, the design screens, Tasks with its count,
/// Resolved issues as threads; or a file a link opened that no tab shows.
struct FeatureTabContent: View {
    @ObservedObject var model: FeaturesModel
    let feature: Feature
    let layout: FeaturesLayout
    let revision: Int
    @EnvironmentObject private var store: ProjectDocsStore

    var body: some View {
        if let file = model.looseFile {
            page(file, context: CommentPageContext(kind: file.hasSuffix(".md") ? .markdown : .page, tab: file, label: file))
        } else if let tab = model.tab {
            switch tab.kind {
            case .design:
                design(tab)
            case .how:
                if tab.isMissing { missing(tab) } else {
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            DocsPageOptionsBar(navigation: model.navigation, showsWidth: false)
                        }
                        .padding(.horizontal, AppShellTokens.paddingL)
                        .padding(.vertical, AppShellTokens.paddingS)
                        page(tab.file ?? "", context: CommentPageContext(kind: .page, tab: tab.id, label: tab.label))
                    }
                }
            case .tasks:
                if tab.isMissing { missing(tab) } else {
                    VStack(spacing: 0) {
                        if let summary = model.taskSummary { TaskSummaryBar(summary: summary) }
                        page(tab.file ?? "", context: CommentPageContext(kind: .markdown, tab: tab.id, label: tab.label))
                    }
                }
            case .issues:
                if tab.isMissing { missing(tab) } else { threads(tab) }
            case .info, .decisions, .security, .extra:
                if tab.isMissing { missing(tab) } else {
                    page(tab.file ?? "", context: CommentPageContext(kind: .markdown, tab: tab.id, label: tab.label))
                }
            }
        } else {
            DocsHint(text: "Reading \(feature.title)…")
        }
    }

    private func url(_ path: String) -> URL? {
        store.pageURL(projectID: model.projectID, docsPath: "features/\(feature.id)/\(path)")
    }

    private func missing(_ tab: FeatureTab) -> some View {
        DocsHint(text: "No \(tab.file ?? tab.label) in features/\(feature.id)/ yet.")
    }

    /// One file of the feature: Markdown rendered, HTML as a page.
    @ViewBuilder
    private func page(_ path: String, context: CommentPageContext, sized: Bool = false) -> some View {
        if let url = url(path) {
            FeatureDocPage(source: path.hasSuffix(".md") ? .markdownFile(url) : .html(url), context: context, model: model, revision: revision,
                           contentWidth: sized ? model.navigation.designWidth.points : nil, theme: model.navigation.pageTheme)
                .id(url)
        }
    }

    // MARK: Design

    @ViewBuilder
    private func design(_ tab: FeatureTab) -> some View {
        if let screen = model.screen(of: tab) {
            VStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppShellTokens.paddingM) {
                        screenStrip(tab, picked: screen)
                        DocsPageOptionsBar(navigation: model.navigation)
                    }
                    VStack(alignment: .trailing, spacing: AppShellTokens.paddingXS) {
                        screenStrip(tab, picked: screen)
                        DocsPageOptionsBar(navigation: model.navigation)
                    }
                }
                .padding(.horizontal, AppShellTokens.paddingL)
                .padding(.vertical, AppShellTokens.paddingS)
                page(screen.file, context: CommentPageContext(kind: .screen, tab: tab.id, label: tab.label, screen: screen.file), sized: true)
            }
        } else {
            DocsHint(text: "No screens in features/\(feature.id)/design/ yet.")
        }
    }

    private func screenStrip(_ tab: FeatureTab, picked: DesignScreen) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppShellTokens.paddingXS) {
                ForEach(tab.screens) { screen in
                    FeatureTabButton(label: screen.label, isSelected: screen.file == picked.file, isMissing: false, size: 11) {
                        model.pick(screen: screen.file)
                    }
                }
            }
        }
        .frame(minWidth: 160)
    }

    // MARK: Resolved issues

    @ViewBuilder
    private func threads(_ tab: FeatureTab) -> some View {
        let threads = model.threads
        let context = CommentPageContext(kind: .markdown, tab: tab.id, label: tab.label)
        if threads.isEmpty {
            // No `## <id>: <title>` block yet: the file as it is.
            page(tab.file ?? "", context: context)
        } else if let thread = model.thread, let base = url(tab.file ?? "") {
            let beside = layout.threadsBeside(panelShown: model.navigation.showsComments)
            let content = FeatureDocPage(source: .markdown(thread.markdown, base: base), context: context, model: model, revision: revision)
                .id(thread.id)
            if beside {
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(threads) { item in
                                ThreadRow(thread: item, isSelected: item.id == thread.id) { model.pick(thread: item.id) }
                            }
                        }
                        .padding(AppShellTokens.paddingM)
                    }
                    .frame(width: 220)
                    Divider()
                    content
                }
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: AppShellTokens.paddingS) {
                        Picker("Thread", selection: Binding(get: { thread.id }, set: { model.pick(thread: $0) })) {
                            ForEach(threads) { item in
                                Text("\(item.id) · \(item.title)\(item.status.isEmpty ? "" : " (\(item.status))")").tag(item.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        Spacer(minLength: 0)
                        Text("\(threads.filter { !$0.isResolved }.count) open of \(threads.count)")
                            .scaledFont(.system(size: 10))
                            .foregroundStyle(AppShellTokens.tertiaryInk)
                            .fixedSize()
                    }
                    .padding(.horizontal, AppShellTokens.paddingL)
                    .padding(.vertical, AppShellTokens.paddingS)
                    Divider()
                    content
                }
            }
        }
    }
}

private struct ThreadRow: View {
    let thread: IssueThread
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(thread.title.isEmpty ? thread.id : thread.title)
                    .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(thread.isResolved ? AppShellTokens.secondaryInk : Color.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: AppShellTokens.paddingXS) {
                    Text(thread.id)
                        .scaledFont(.system(size: 10, design: .monospaced))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                    if !thread.status.isEmpty {
                        Text(thread.status)
                            .scaledFont(.system(size: 10, weight: .medium))
                            .foregroundStyle(thread.isResolved ? AppShellTokens.tertiaryInk : Color.orange)
                            .lineLimit(1)
                    }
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

/// "14 of 21 done" over a bar, above `tasks.md`.
private struct TaskSummaryBar: View {
    let summary: TaskSummary

    var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Text("\(summary.done) of \(summary.total) done")
                .scaledFont(.system(size: 11, weight: .medium))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize()
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(summary.done == summary.total ? Color.green : Color.accentColor)
                        .frame(width: proxy.size.width * CGFloat(summary.done) / CGFloat(max(summary.total, 1)))
                }
            }
            .frame(height: 5)
            .frame(maxWidth: 220)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(summary.done) of \(summary.total) tasks done")
    }
}
