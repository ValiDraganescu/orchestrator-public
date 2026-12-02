import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Outcome of reading the project root's build files (`ProjectScripts`)
/// for the "From project" branch.
enum ProjectTaskLoad: Equatable {
    case loading
    case loaded([ProjectScript])
    /// Nothing found: the tab is disabled with this reason.
    case none(reason: String)
}

/// "From project" branch: every command the project already defines
/// (`ProjectScripts`: `package.json` scripts, Makefile targets, `just`
/// recipes, Taskfile, deno, Composer, mise, poe / PDM, Rake, Fastlane,
/// Swift, Xcode, Gradle, Go, Cargo, Docker…), grouped by where it was
/// found, with a filter. Picking one fills the parent sheet's name and
/// command (`pnpm run dev`, `make build`, `just test`, …).
struct NewRunConfigTasksBranch: View {
    let load: ProjectTaskLoad
    @Binding var selectedTask: String?
    let onSelect: (ProjectScript) -> Void

    @State private var filter = ""

    var body: some View {
        switch load {
        case .loading:
            HStack(spacing: AppShellTokens.paddingM) {
                ProgressView().controlSize(.small)
                Text("Reading the project's task files\u{2026}")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, AppShellTokens.paddingL)

        case .none(let reason):
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                HStack(spacing: AppShellTokens.paddingM) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text(reason)
                        .scaledFont(.callout)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                Text("Switch to Custom command to author one by hand.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, AppShellTokens.paddingL)

        case .loaded(let tasks):
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                HStack(spacing: AppShellTokens.paddingM) {
                    Text("\(tasks.count) command\(tasks.count == 1 ? "" : "s") in \(groups(tasks).count) file\(groups(tasks).count == 1 ? "" : "s")")
                        .scaledFont(.caption2)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Spacer()
                    TextField("Filter", text: $filter)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 160)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
                        let shown = visible(tasks)
                        ForEach(groups(shown), id: \.source) { group in
                            Text(group.source)
                                .scaledFont(.caption2.bold())
                                .foregroundStyle(AppShellTokens.secondaryInk)
                                .padding(.horizontal, AppShellTokens.paddingL)
                                .padding(.top, AppShellTokens.paddingS)
                            ForEach(group.items) { task in
                                taskRow(task, isSelected: selectedTask == task.id)
                            }
                        }
                        if shown.isEmpty {
                            Text("Nothing matches \u{201C}\(filter)\u{201D}.")
                                .scaledFont(.caption)
                                .foregroundStyle(AppShellTokens.secondaryInk)
                                .padding(AppShellTokens.paddingL)
                        }
                    }
                    .padding(.vertical, AppShellTokens.paddingXS)
                }
                .frame(minHeight: 200, maxHeight: 300)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard)
                        .fill(AppShellTokens.panelBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard)
                        .stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth)
                )
            }
        }
    }

    /// By where each was found, in the detector's order.
    private func groups(_ tasks: [ProjectScript]) -> [(source: String, items: [ProjectScript])] {
        var order: [String] = []
        var by: [String: [ProjectScript]] = [:]
        for task in tasks {
            if by[task.source] == nil { order.append(task.source) }
            by[task.source, default: []].append(task)
        }
        return order.map { ($0, by[$0] ?? []) }
    }

    private func visible(_ tasks: [ProjectScript]) -> [ProjectScript] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return tasks }
        return tasks.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.detail.localizedCaseInsensitiveContains(query)
                || $0.command.localizedCaseInsensitiveContains(query) || $0.source.localizedCaseInsensitiveContains(query)
        }
    }

    private func taskRow(_ task: ProjectScript, isSelected: Bool) -> some View {
        Button {
            onSelect(task)
        } label: {
            HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.name)
                        .scaledFont(.callout.bold())
                        .foregroundStyle(.primary)
                    if !task.detail.isEmpty {
                        Text(task.detail)
                            .scaledFont(.caption.monospaced())
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                Text(task.command)
                    .scaledFont(.caption2.monospaced())
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingM)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(task.command)
    }
}
