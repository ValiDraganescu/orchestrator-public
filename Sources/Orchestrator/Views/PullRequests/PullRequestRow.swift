import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// The list's columns past PR and Title, in the order they show.
enum PullRequestColumn: CaseIterable {
    case author, branch, ci, size, age, review

    var width: CGFloat {
        switch self {
        case .author: return PullRequestColumns.author
        case .branch: return PullRequestColumns.branch
        case .ci: return PullRequestColumns.ci
        case .size: return PullRequestColumns.size
        case .age: return PullRequestColumns.age
        case .review: return PullRequestColumns.review
        }
    }
}

/// The list's fixed column widths; the Title column takes the rest.
enum PullRequestColumns {
    static let number: CGFloat = 56
    static let author: CGFloat = 130
    static let branch: CGFloat = 190
    static let ci: CGFloat = 118
    static let size: CGFloat = 120
    static let age: CGFloat = 44
    static let review: CGFloat = 170
    static let gap: CGFloat = 12
    /// The least the Title column is left before a column goes.
    static let titleMinimum: CGFloat = 180
    /// The order columns go in as the list narrows; Review stays.
    static let dropOrder: [PullRequestColumn] = [.branch, .size, .ci, .age, .author]

    /// The columns that fit `width` (the list's), leaving the title its
    /// minimum: a narrow window, or the detail pane beside the list, drops
    /// Branch first, then Size, CI, Age and Author, rather than pushing the
    /// list (and with it the whole window's content) past the window's edge.
    /// `width` 0 is "not measured yet": every column.
    static func shown(in width: CGFloat) -> [PullRequestColumn] {
        let all = PullRequestColumn.allCases
        // The row's insets (paddingXL each side plus the selection's
        // paddingXS), the PR number, the title's minimum and their gaps.
        let fixed = 2 * (AppShellTokens.paddingXL + AppShellTokens.paddingXS) + number + gap + titleMinimum
        let indices = PaneFit.shown(all.map { $0.width + gap },
                                    dropOrder: dropOrder.compactMap { all.firstIndex(of: $0) },
                                    into: width > 0 ? max(1, width - fixed) : 0)
        return indices.map { all[$0] }
    }
}

/// Column titles over the rows.
struct PullRequestColumnHeader: View {
    let columns: [PullRequestColumn]

    var body: some View {
        HStack(spacing: PullRequestColumns.gap) {
            SectionLabel("PR").frame(width: PullRequestColumns.number, alignment: .leading)
            SectionLabel("Title").frame(maxWidth: .infinity, alignment: .leading)
            ForEach(columns, id: \.self) { column in
                SectionLabel(title(column)).frame(width: column.width, alignment: .leading)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingS)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func title(_ column: PullRequestColumn) -> String {
        switch column {
        case .author: return "Author"
        case .branch: return "Branch"
        case .ci: return "CI"
        case .size: return "Size"
        case .age: return "Age"
        case .review: return "Review"
        }
    }
}

/// One pull request: PR · Title · Author · Branch · CI · Size · Age · Review.
struct PullRequestRow: View {
    let pr: PullRequestSummary
    let review: ReviewRecord?
    let findingCount: Int
    let isSelected: Bool
    /// The user's gh login, for the "· you" marker; nil when unknown.
    let login: String?
    let now: Date
    /// The columns past PR and Title (`PullRequestColumns.shown(in:)`).
    var columns: [PullRequestColumn] = PullRequestColumn.allCases
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: PullRequestColumns.gap) {
                MonoText("#\(pr.number)", color: isSelected ? .white.opacity(0.85) : .secondary)
                    .frame(width: PullRequestColumns.number, alignment: .leading)
                HStack(spacing: 6) {
                    if pr.isDraft {
                        Chip(label: "draft", color: .secondary, size: .compact)
                    }
                    Text(pr.title)
                        .scaledFont(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(columns, id: \.self) { column in
                    cell(column)
                        .frame(width: column.width, alignment: .leading)
                }
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, AppShellTokens.paddingXL)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .padding(.horizontal, AppShellTokens.paddingXS)
            .opacity(pr.state == .merged ? 0.75 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(pr.title)
    }

    @ViewBuilder
    private func cell(_ column: PullRequestColumn) -> some View {
        switch column {
        case .author:
            author
        case .branch:
            MonoText("\(pr.headRef) → \(pr.baseRef)", color: isSelected ? .white.opacity(0.85) : .secondary)
                .truncationMode(.middle)
        case .ci:
            CheckRollupChip(rollup: pr.checks, size: .compact)
        case .size:
            HStack(spacing: 4) {
                LineCounts(added: pr.additions, deleted: pr.deletions, onAccent: isSelected)
                MonoText("· \(pr.changedFiles)", size: 10, color: isSelected ? .white.opacity(0.85) : .secondary)
            }
        case .age:
            Text(PullRequestFormatting.age(pr.createdAt, now: now))
                .scaledFont(.system(size: 11))
                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
        case .review:
            reviewPill
        }
    }

    private var author: some View {
        HStack(spacing: 4) {
            Text(pr.author)
                .scaledFont(.system(size: 12))
                .lineLimit(1)
            if let login, login.caseInsensitiveCompare(pr.author) == .orderedSame {
                Text("· you")
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.75) : Color.secondary)
            }
        }
    }

    @ViewBuilder
    private var reviewPill: some View {
        if pr.state == .merged, review == nil {
            Chip(label: "merged · no review", color: isSelected ? .white : .secondary, style: isSelected ? .outlined : .filled, size: .compact)
        } else {
            ReviewStatePill(review: review, findingCount: findingCount, size: .compact, onAccent: isSelected)
        }
    }
}

#Preview("Rows") {
    VStack(spacing: 0) {
        PullRequestColumnHeader(columns: PullRequestColumn.allCases)
        PullRequestRow(pr: PullRequestsMockData.open[0], review: nil, findingCount: 0, isSelected: true, login: "ValiDraganescu", now: PullRequestsMockData.now) {}
        PullRequestRow(pr: PullRequestsMockData.open[1], review: PullRequestsMockData.review, findingCount: 7, isSelected: false, login: "ValiDraganescu", now: PullRequestsMockData.now) {}
        PullRequestRow(pr: PullRequestsMockData.merged[0], review: nil, findingCount: 0, isSelected: false, login: nil, now: PullRequestsMockData.now) {}
    }
    .frame(width: 1200)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
