import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Board 1's list: filter segment, search, the column header, the open
/// PRs and the "Recently merged" group under them.
struct PullRequestList: View {
    let open: [PullRequestSummary]
    let merged: [PullRequestSummary]
    /// Latest review of a PR and its finding count, from the store.
    let reviewLookup: (Int) -> (ReviewRecord?, Int)
    @Binding var filter: PullRequestFilter
    @Binding var search: String
    let selectedNumber: Int?
    /// The user's gh login (`store.gitHubLogin(project:)`), nil until the
    /// first refresh completes: "Mine" is empty and "· you" is hidden
    /// meanwhile. "Needs my review" reads `pr.reviewRequested`, which the
    /// store marks with the same login.
    let login: String?
    let isRefreshing: Bool
    let select: (Int) -> Void
    /// The list's width, which picks the columns (`PullRequestColumns.shown`).
    @State private var width: CGFloat = 0

    var body: some View {
        let columns = PullRequestColumns.shown(in: width)
        VStack(spacing: 0) {
            controls
            Divider()
            PullRequestColumnHeader(columns: columns)
            ScrollView {
                LazyVStack(spacing: 1) {
                    let now = Date()
                    let shown = filteredOpen
                    if shown.isEmpty && (filter != .merged || filteredMerged.isEmpty) {
                        emptyRows
                    }
                    ForEach(shown) { pr in row(pr, now: now, columns: columns) }
                    if filter != .merged || !filteredOpen.isEmpty {
                        if !filteredMerged.isEmpty {
                            SectionLabel("Recently merged")
                                .padding(.horizontal, AppShellTokens.paddingXL)
                                .padding(.top, AppShellTokens.paddingXL)
                                .padding(.bottom, AppShellTokens.paddingS)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .overlay(alignment: .bottom) { Divider() }
                        }
                    }
                    ForEach(filteredMerged) { pr in row(pr, now: now, columns: columns) }
                    Spacer(minLength: 40)
                }
                .padding(.vertical, AppShellTokens.paddingXS)
            }
        }
        // The width it's given, never what the columns ask for, so a
        // narrower list drops columns instead of growing past it.
        .frame(minWidth: 0, maxWidth: .infinity)
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width = $0 }
    }

    /// Filters, search and the refresh spinner on one line; the search
    /// goes under the filters when the list is too narrow for both (the
    /// detail pane beside it, a narrow window), and the filters become a
    /// pop-up when even they don't fit.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppShellTokens.paddingL) {
                filterPicker(segmented: true)
                SearchBar(placeholder: "Search title, author, branch", text: $search)
                    .frame(minWidth: 200, maxWidth: 420)
                Spacer(minLength: 0)
                spinner
            }
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                HStack(spacing: AppShellTokens.paddingL) {
                    filterPicker(segmented: true)
                    Spacer(minLength: 0)
                    spinner
                }
                SearchBar(placeholder: "Search title, author, branch", text: $search)
            }
            // Too narrow for the segments: a pop-up of the same filters.
            HStack(spacing: AppShellTokens.paddingS) {
                filterPicker(segmented: false)
                SearchBar(placeholder: "Search", text: $search)
                spinner
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    @ViewBuilder
    private func filterPicker(segmented: Bool) -> some View {
        let picker = Picker("Filter", selection: $filter) {
            ForEach(PullRequestFilter.allCases, id: \.self) { f in
                Text(f.label).tag(f)
            }
        }
        .labelsHidden()
        .fixedSize()
        if segmented {
            picker.pickerStyle(.segmented)
        } else {
            picker.pickerStyle(.menu)
        }
    }

    @ViewBuilder
    private var spinner: some View {
        if isRefreshing {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder
    private var emptyRows: some View {
        let text: String = {
            if !search.isEmpty { return "No pull request matches \u{201C}\(search)\u{201D}" }
            switch filter {
            case .open: return isRefreshing ? "Loading pull requests…" : "No open pull requests"
            case .needsReview: return login == nil ? "Your gh login is still loading, so nothing can be marked as waiting for you" : "Nothing waiting for your review"
            case .mine: return login == nil ? "Your gh login is unknown, so nothing can be marked as yours" : "No open pull requests of yours"
            case .merged: return "No recently merged pull requests"
            }
        }()
        Text(text)
            .scaledFont(.system(size: 12))
            .foregroundStyle(AppShellTokens.secondaryInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
    }

    private func row(_ pr: PullRequestSummary, now: Date, columns: [PullRequestColumn]) -> some View {
        let (review, count) = reviewLookup(pr.number)
        return PullRequestRow(pr: pr, review: review, findingCount: count, isSelected: pr.number == selectedNumber, login: login, now: now, columns: columns) {
            select(pr.number)
        }
    }

    // MARK: Filtering

    private func matchesSearch(_ pr: PullRequestSummary) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        if q.hasPrefix("#"), let n = Int(q.dropFirst()) { return pr.number == n }
        return pr.title.localizedCaseInsensitiveContains(q)
            || pr.author.localizedCaseInsensitiveContains(q)
            || pr.headRef.localizedCaseInsensitiveContains(q)
            || String(pr.number).contains(q)
    }

    private var filteredOpen: [PullRequestSummary] {
        switch filter {
        case .merged:
            return []
        case .open:
            return open.filter(matchesSearch)
        case .mine:
            guard let login else { return [] }
            return open.filter { $0.author.caseInsensitiveCompare(login) == .orderedSame && matchesSearch($0) }
        case .needsReview:
            // Requested from the user and not answered from here yet: a
            // posted review is no longer waiting for them.
            return open.filter { pr in
                guard pr.reviewRequested, matchesSearch(pr) else { return false }
                let (review, _) = reviewLookup(pr.number)
                return review?.status != .posted
            }
        }
    }

    private var filteredMerged: [PullRequestSummary] {
        switch filter {
        case .open, .merged: return merged.filter(matchesSearch)
        case .mine:
            guard let login else { return [] }
            return merged.filter { $0.author.caseInsensitiveCompare(login) == .orderedSame && matchesSearch($0) }
        case .needsReview: return []
        }
    }
}

#Preview("List") {
    @Previewable @State var filter = PullRequestFilter.open
    @Previewable @State var search = ""
    PullRequestList(
        open: PullRequestsMockData.open, merged: PullRequestsMockData.merged,
        reviewLookup: { n in n == 197 ? (PullRequestsMockData.review, 7) : (nil, 0) },
        filter: $filter, search: $search, selectedNumber: 198, login: "ValiDraganescu", isRefreshing: false,
        select: { _ in })
    .frame(width: 1200, height: 500)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
