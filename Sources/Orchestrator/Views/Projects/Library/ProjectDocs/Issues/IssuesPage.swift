import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// Library ▸ Issues: New (`tasks.md`) and Archive (`tasks-archive.md`), a tag filter and a text
/// search over a sortable table, and the picked row's thread beside it (below it in a narrow pane).
/// Everything the operator picks is in `ProjectDocsNavigation`.
struct IssuesPage: View {
    let project: RootProject
    let docs: URL
    @EnvironmentObject private var store: ProjectDocsStore

    var body: some View {
        IssuesPageBody(projectID: project.id, docs: docs, navigation: store.navigation(for: project.id),
                       revision: store.revision(of: project.id))
    }
}

private struct IssuesPageBody: View {
    let projectID: UUID
    let docs: URL
    @ObservedObject var navigation: ProjectDocsNavigation
    let revision: Int
    @EnvironmentObject private var store: ProjectDocsStore
    @Environment(\.openDocsLink) private var openDocsLink
    @State private var snapshot: IssuesSnapshot?
    /// Goes up with every snapshot, so the listing is made again from new rows.
    @State private var generation = 0
    @State private var listing: IssuesListing?

    /// Under this the thread goes below the table.
    private static let besideWidth: CGFloat = 1000

    private struct ListingKey: Equatable {
        let generation: Int
        let archive: Bool
        let tags: [String]
        let query: String
        let sort: IssueSort
    }

    private struct RevealKey: Equatable {
        let id: String?
        let stacked: Bool
        let rows: Int
    }

    /// The tag filter of the view on show: New and Archive each keep their own.
    private var tags: [String] { navigation.showsIssueArchive ? navigation.archiveIssueTags : navigation.issueTags }

    private func setTags(_ tags: [String]) {
        if navigation.showsIssueArchive { navigation.archiveIssueTags = tags } else { navigation.issueTags = tags }
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let beside = size.width >= Self.besideWidth
            let threadWidth = min(560, (size.width * 0.46).rounded())
            let showsThread = navigation.issueID != nil && snapshot != nil
            if beside {
                HStack(spacing: 0) {
                    list(width: showsThread ? size.width - threadWidth - 1 : size.width, stacked: false)
                    if showsThread {
                        Divider()
                        thread.frame(width: threadWidth)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    list(width: size.width, stacked: showsThread)
                    if showsThread {
                        Divider()
                        thread.frame(height: max(220, (size.height * 0.5).rounded()))
                    }
                }
            }
        }
        .task(id: revision) {
            let docs = self.docs
            let loaded = await Task.detached(priority: .userInitiated) { IssuesSnapshot.load(docs: docs) }.value
            guard !Task.isCancelled else { return }
            snapshot = loaded
            generation += 1
        }
        .task(id: ListingKey(generation: generation, archive: navigation.showsIssueArchive, tags: tags,
                             query: navigation.issueQuery, sort: navigation.issueSort)) {
            guard let snapshot else { return }
            let rows = snapshot.rows(archive: navigation.showsIssueArchive)
            let (tags, query, sort) = (self.tags, navigation.issueQuery, navigation.issueSort)
            let made = await Task.detached(priority: .userInitiated) {
                IssuesListing.make(rows, tags: tags, query: query, sort: sort)
            }.value
            guard !Task.isCancelled else { return }
            if listing != made { listing = made }
        }
    }

    // MARK: The list

    private func list(width: CGFloat, stacked: Bool) -> some View {
        VStack(spacing: 0) {
            IssuesHeader(navigation: navigation, snapshot: snapshot, listing: listing, folder: IssueTracker(docs: docs).folder,
                         hasFilter: !tags.isEmpty || !navigation.issueQuery.trimmingCharacters(in: .whitespaces).isEmpty) {
                setTags([])
                navigation.issueQuery = ""
            }
            if let listing {
                table(listing, columns: IssueColumn.fitting(width, hasTags: listing.hasTags), stacked: stacked)
            } else {
                Divider()
                DocsHint(text: "Reading the tracker…")
            }
        }
        .frame(width: width > 0 ? width : nil)
    }

    /// `stacked`: the thread is under the table, which is short then, so the picked row is
    /// brought to its middle (the tag filter scrolls away above it).
    private func table(_ listing: IssuesListing, columns: [IssueColumn], stacked: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    if !listing.groups.isEmpty {
                        IssuesFilterBar(groups: listing.groups) { setTags(IssuesListing.toggling($0, in: tags)) }
                    }
                    Section {
                        ForEach(listing.rows) { row in
                            IssueRowView(row: row, columns: columns, isSelected: row.id.lowercased() == navigation.issueID?.lowercased()) {
                                navigation.pendingAnchor = nil
                                navigation.issueID = row.id
                            }
                            .docsReferenceDrag(DocsReference.issue(id: row.id, title: row.title, docs: docs))
                        }
                        if listing.rows.isEmpty {
                            Text(emptyText(listing))
                                .scaledFont(.system(size: 12))
                                .foregroundStyle(AppShellTokens.secondaryInk)
                                .padding(AppShellTokens.paddingXXL)
                                .frame(maxWidth: .infinity)
                        }
                    } header: {
                        IssueColumnHeader(columns: columns, sort: $navigation.issueSort)
                    }
                }
            }
            .onChange(of: RevealKey(id: navigation.issueID?.lowercased(), stacked: stacked, rows: listing.rows.count), initial: true) { _, key in
                // A row picked by a link comes into view; one already on screen stays where it is.
                guard let id = key.id, let row = listing.rows.first(where: { $0.id.lowercased() == id }) else { return }
                proxy.scrollTo(row.id, anchor: stacked ? .center : nil)
            }
        }
    }

    private func emptyText(_ listing: IssuesListing) -> String {
        let kind = navigation.showsIssueArchive ? "closed" : "open"
        guard listing.total > 0 else { return navigation.showsIssueArchive ? "Nothing archived yet." : "No open issues." }
        let query = !navigation.issueQuery.trimmingCharacters(in: .whitespaces).isEmpty
        switch (!tags.isEmpty, query) {
        case (true, true): return "No \(kind) issue matches these tags and the search."
        case (true, false): return "No \(kind) issue matches these tags."
        default: return "No \(kind) issue matches the search."
        }
    }

    // MARK: The thread

    @ViewBuilder
    private var thread: some View {
        if let id = navigation.issueID, let snapshot {
            let found = snapshot.row(id)
            IssueThreadPane(
                id: found?.row.id ?? id, row: found?.row, isArchived: found?.isArchived ?? false, thread: snapshot.thread(id),
                pageURL: store.pageURL(projectID: projectID, docsPath: "issues/\(IssueTracker.threadsFile)"),
                file: IssueTracker(docs: docs).folder.appendingPathComponent(IssueTracker.threadsFile), revision: revision,
                onOpen: { openDocsLink($0) },
                onPick: { pick($0) },
                close: { navigation.issueID = nil })
        }
    }

    /// A link in a thread named another thread: show it, in the view that lists its row.
    private func pick(_ id: String) {
        navigation.issueID = id
        if let found = snapshot?.row(id), found.isArchived != navigation.showsIssueArchive {
            navigation.showsIssueArchive = found.isArchived
        }
    }
}

/// The top of the Issues page: New / Archive, the severity counts, the tracker's files, then the
/// search field with how many rows show.
private struct IssuesHeader: View {
    @ObservedObject var navigation: ProjectDocsNavigation
    let snapshot: IssuesSnapshot?
    let listing: IssuesListing?
    let folder: URL
    let hasFilter: Bool
    let clear: () -> Void
    @Environment(\.openDocsFile) private var openDocsFile

    private static let files: [(name: String, label: String)] = [
        ("README.md", "About and tags"), ("decisions.md", "Decisions"), (IssueTracker.openFile, "New (\(IssueTracker.openFile))"),
        (IssueTracker.archiveFile, "Archive (\(IssueTracker.archiveFile))"), (IssueTracker.threadsFile, "Threads (\(IssueTracker.threadsFile))"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack(spacing: AppShellTokens.paddingL) {
                Picker("Rows", selection: $navigation.showsIssueArchive) {
                    Text(snapshot.map { "New  \($0.open.count)" } ?? "New").tag(false)
                    Text(snapshot.map { "Archive  \($0.archive.count)" } ?? "Archive").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if let listing {
                    ViewThatFits(in: .horizontal) {
                        severities(listing, named: true)
                        severities(listing, named: false)
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    ForEach(Self.files, id: \.name) { file in
                        Button(file.label) { openDocsFile(folder.appendingPathComponent(file.name)) }
                    }
                } label: {
                    Image(systemName: "doc.text")
                        .scaledFont(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Open one of the tracker's files")
            }
            HStack(spacing: AppShellTokens.paddingL) {
                SearchBar(placeholder: "Search ID, title or area", text: $navigation.issueQuery)
                    .frame(maxWidth: 300)
                if let listing {
                    Text(count(listing))
                        .scaledFont(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                        .fixedSize()
                }
                if hasFilter {
                    Button("Clear filter", action: clear)
                        .buttonStyle(.plain)
                        .scaledFont(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppShellTokens.selectedInk)
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, IssueColumn.inset)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    private func severities(_ listing: IssuesListing, named: Bool) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            ForEach(listing.severities) { item in
                Chip(label: named ? "\(item.count) \(item.severity)" : "\(item.count)", color: IssuesStyle.color(severity: item.severity),
                     size: .large)
                    .fixedSize()
                    .help("\(item.count) \(navigation.showsIssueArchive ? "closed" : "open") \(item.severity)")
            }
        }
    }

    private func count(_ listing: IssuesListing) -> String {
        let kind = navigation.showsIssueArchive ? "closed" : "open"
        return listing.rows.count == listing.total ? "\(listing.total) \(kind) issues" : "\(listing.rows.count) of \(listing.total) \(kind) issues"
    }
}
