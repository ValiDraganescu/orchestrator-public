import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The feature list: a filter, "show done", New feature, and one row per feature, newest first.
struct FeatureList: View {
    @ObservedObject var model: FeaturesModel
    let width: CGFloat
    /// Set when the list has taken the page's place (a narrow pane): a button back to the page.
    var onClose: (() -> Void)? = nil

    var body: some View {
        let rows = model.visibleRows
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        FeatureListRow(row: row, agent: model.agentName(row.owner), isSelected: row.id == model.feature?.id) {
                            model.pick(feature: row.id)
                        }
                        .contextMenu {
                            Button(row.feature.isDone ? "Mark Not Done" : "Mark Done") {
                                Task { await model.setDone(!row.feature.isDone, feature: row.id) }
                            }
                        }
                    }
                    if rows.isEmpty {
                        Text(emptyText)
                            .scaledFont(.system(size: 11))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .padding(AppShellTokens.paddingM)
                    }
                }
                .padding(AppShellTokens.paddingM)
            }
        }
        .frame(width: width)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private var emptyText: String {
        guard let all = model.rows else { return "Reading the features…" }
        if all.isEmpty { return "No feature folders yet." }
        return "No feature matches."
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingS) {
                if let onClose {
                    Button(action: onClose) { Image(systemName: "sidebar.left").scaledFont(.system(size: 12)) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Back to the feature")
                        .accessibilityLabel("Back to the feature")
                }
                HStack(spacing: AppShellTokens.paddingXS) {
                    Image(systemName: "magnifyingglass")
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                    TextField("Filter features", text: model.binding(\.featureQuery))
                        .textFieldStyle(.plain)
                        .scaledFont(.system(size: 12))
                    if !model.navigation.featureQuery.isEmpty {
                        Button { model.navigation.featureQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill").scaledFont(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .help("Clear the filter")
                    }
                }
                .padding(.horizontal, AppShellTokens.paddingS)
                .padding(.vertical, AppShellTokens.paddingXS)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
                Button { model.createError = nil; model.isCreating = true } label: {
                    Image(systemName: "plus").scaledFont(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("New feature")
                .accessibilityLabel("New feature")
            }
            HStack(spacing: AppShellTokens.paddingS) {
                Text(countText)
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if model.doneCount > 0 {
                    Toggle("Done", isOn: model.binding(\.showsDoneFeatures))
                        .toggleStyle(.checkbox)
                        .controlSize(.mini)
                        .scaledFont(.system(size: 10))
                        .help("List the features whose status is Done")
                }
            }
        }
        .padding(AppShellTokens.paddingM)
    }

    private var countText: String {
        let all = model.rows?.count ?? 0
        let shown = model.visibleRows.count
        return shown == all ? "\(all) feature\(all == 1 ? "" : "s")" : "\(shown) of \(all)"
    }
}

private struct FeatureListRow: View {
    let row: FeatureRow
    let agent: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let feature = row.feature
        Button(action: action) {
            HStack(alignment: .top, spacing: AppShellTokens.paddingS) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(feature.title)
                        .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(feature.isDone ? AppShellTokens.secondaryInk : Color.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(statusLine)
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                    if let agent {
                        HStack(spacing: 3) {
                            Image(systemName: "person.crop.circle").scaledFont(.system(size: 9))
                            Text(agent).scaledFont(.system(size: 10)).lineLimit(1)
                        }
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .help("Claimed by \(agent). Your comments go to the agent beside the page, or to \(agent) when none shows.")
                    }
                }
                Spacer(minLength: 0)
                if row.waiting > 0 {
                    Text("\(row.waiting)")
                        .scaledFont(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange, in: Capsule())
                        .help("\(row.waiting) comment\(row.waiting == 1 ? "" : "s") waiting for an answer")
                        .accessibilityLabel("\(row.waiting) comments waiting for an answer")
                }
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
            .opacity(feature.isDone && !isSelected ? 0.7 : 1)
        }
        .buttonStyle(.plain)
        .docsReferenceDrag(DocsReference.feature(feature))
    }

    private var statusLine: String {
        let feature = row.feature
        let status = feature.isDone ? "Done" : feature.status
        return [status, String(feature.started.prefix(10))].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
