import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Top strip of the Pull Requests tab: the
/// project picker, then the remote slug, the default branch, the `gh`
/// chip, the open count, "Refreshed Xs ago" and Refresh.
struct PullRequestsHeader: View {
    let root: RootProject?
    let roots: [RootProject]
    let remote: GitHubRemote?
    let openCount: Int
    let isRefreshing: Bool
    let lastRefreshed: Date?
    let refreshError: String?
    let onSelectProject: (UUID) -> Void
    let onRefresh: () -> Void

    var body: some View {
        // Liquid Glass: no bar of its own; the project picker and
        // "Refreshed · Refresh" are glass capsules in one container.
        GlassBarRow(spacing: AppShellTokens.paddingL) {
            Image(systemName: "arrow.triangle.pull")
                .scaledFont(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("Pull Requests")
                .scaledFont(.system(size: 13, weight: .semibold))
            projectMenu
            if let root {
                facts(for: root)
            }
            Spacer()
            if root != nil {
                // Re-renders twice a minute so the "ago" stays honest; a
                // periodic timeline is not a per-frame animation.
                HStack(spacing: AppShellTokens.paddingS) {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(PullRequestFormatting.refreshed(lastRefreshed, now: context.date))
                            .scaledFont(.system(size: 11))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                    }
                    RefreshButton(isRefreshing: isRefreshing, help: "Fetch the pull requests again (gh)", action: onRefresh)
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .padding(.vertical, 3)
                .glassCapsule()
            }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    @ViewBuilder
    private func facts(for root: RootProject) -> some View {
        if let remote {
            MonoText(remote.slug)
            HStack(spacing: 3) {
                MonoText("default")
                MonoText(root.defaultBranch ?? "main", color: .primary)
            }
            if let refreshError {
                Chip(label: "gh", color: GitColors.deleted, icon: "xmark", size: .compact)
                    .help(refreshError)
            } else {
                Chip(label: "gh", color: GitColors.added, icon: "checkmark", size: .compact)
                    .help("Pull requests are read through your gh login")
            }
            Chip(label: "\(openCount) open", color: .secondary, size: .compact)
        } else {
            Chip(label: "no GitHub remote", color: .secondary, size: .compact)
        }
    }

    private var projectMenu: some View {
        Menu {
            ForEach(roots) { r in
                Button {
                    onSelectProject(r.id)
                } label: {
                    if r.id == root?.id {
                        Label(r.displayTitle, systemImage: "checkmark")
                    } else {
                        Text(r.displayTitle)
                    }
                }
            }
        } label: {
            // A `.borderlessButton` menu hands its label to AppKit, which
            // keeps the image and drops a custom view like the badge, so
            // the project's name vanished. A plain button menu renders the
            // SwiftUI label as is; the chevron is drawn here.
            HStack(spacing: 6) {
                if let root {
                    ProjectIconBadge(root: root, size: 18)
                } else {
                    Image(systemName: "folder")
                }
                Text(root?.displayTitle ?? "Select project")
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .scaledFont(.system(size: 9, weight: .semibold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .scaledFont(.system(size: 12, weight: .semibold))
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        // A plain button menu with the system glass on its label. Under
        // `.buttonStyle(.glass)` the label's `ProjectIconBadge` image was
        // stretched to fill the row (~500pt tall), which pushed the dock
        // off every tab (all tabs share one ZStack).
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .menuIndicator(.hidden)
        .fixedSize()
        .help(root?.cwd ?? "")
    }
}

#Preview("Header") {
    PullRequestsHeader(
        root: nil, roots: [], remote: PullRequestsMockData.remote, openCount: 3,
        isRefreshing: false, lastRefreshed: Date().addingTimeInterval(-40), refreshError: nil,
        onSelectProject: { _ in }, onRefresh: {})
    .frame(width: 1100)
}
