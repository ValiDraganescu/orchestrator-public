import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The picked feature: its title and the comment controls, the tabs, the tab on show, and the
/// Comments panel beside it (or over its right edge in a narrow pane).
struct FeatureDetailView: View {
    @ObservedObject var model: FeaturesModel
    let layout: FeaturesLayout
    let revision: Int

    var body: some View {
        if let feature = model.feature {
            VStack(spacing: 0) {
                header(feature)
                tabs(feature)
                Divider()
                if let notice = model.notice { noticeLine(notice) }
                HStack(spacing: 0) {
                    let panel = model.navigation.showsComments
                    if !panel || layout.panelBeside {
                        FeatureTabContent(model: model, feature: feature, layout: layout, revision: revision)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if panel {
                        if layout.panelBeside { Divider() }
                        CommentsPanel(model: model, showsPageOnPick: !layout.panelBeside)
                            .frame(width: layout.panelWidth)
                    }
                }
            }
        } else {
            VStack(spacing: AppShellTokens.paddingL) {
                if !layout.listBeside { listToggle }
                DocsHint(text: model.rows == nil ? "Reading the features…"
                                                 : "No feature folders yet. Start one with New feature, or an agent does with docs_feature_create.")
                    .frame(maxHeight: 60)
                if model.rows != nil {
                    Button("New feature…") { model.createError = nil; model.isCreating = true }
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var listToggle: some View {
        Button { model.navigation.showsFeatureList.toggle() } label: {
            Image(systemName: "sidebar.left").scaledFont(.system(size: 12))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(model.navigation.showsFeatureList ? "Hide the feature list" : "Show the feature list")
        .accessibilityLabel("Feature list")
    }

    private func header(_ feature: Feature) -> some View {
        let open = model.openComments.count
        return HStack(spacing: AppShellTokens.paddingM) {
            if !layout.listBeside { listToggle }
            Text(feature.title)
                .scaledFont(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(feature.title)
            if !feature.status.isEmpty, layout.showsStatus {
                Text(feature.isDone ? "Done" : feature.status)
                    .scaledFont(.system(size: 10, weight: .medium))
                    .foregroundStyle(feature.isDone ? Color.green : AppShellTokens.secondaryInk)
                    .lineLimit(1)
                    .padding(.horizontal, AppShellTokens.paddingS)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .frame(maxWidth: 220, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(feature.status)
                    .layoutPriority(-1)
            }
            Spacer(minLength: AppShellTokens.paddingS)
            Button {
                Task { await model.setDone(!feature.isDone, feature: feature.id) }
            } label: {
                Label(feature.isDone ? "Not done" : "Mark done",
                      systemImage: feature.isDone ? "arrow.uturn.backward.circle" : "checkmark.circle")
                    .scaledFont(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .help(feature.isDone ? "Set the status back to what it was before Done" : "Set the status to Done (the current one is kept, to come back to)")
            Toggle(isOn: model.binding(\.commentMode)) {
                Label("Comment", systemImage: "plus.bubble").scaledFont(.system(size: 11))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .fixedSize()
            .help("Click anything on the page to comment on it (Esc to stop)")
            Toggle(isOn: model.binding(\.showsComments)) {
                Label(open > 0 ? "Comments \(open)" : "Comments", systemImage: "bubble.left.and.bubble.right").scaledFont(.system(size: 11))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .fixedSize()
            .help(open > 0 ? "\(open) open comment\(open == 1 ? "" : "s")" : "The comments on this feature")
            .overlay(alignment: .topTrailing) {
                // The count stays in sight when the label is only its symbol.
                if open > 0, !layout.showsButtonLabels {
                    Text("\(open)")
                        .scaledFont(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .background(Color.orange, in: Capsule())
                        .offset(x: 4, y: -4)
                        .allowsHitTesting(false)
                }
            }
        }
        .labelStyle(HeaderLabelStyle(showsTitle: layout.showsButtonLabels))
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.top, AppShellTokens.paddingM)
        .padding(.bottom, AppShellTokens.paddingXS)
    }

    private func tabs(_ feature: Feature) -> some View {
        let picked = model.looseFile == nil ? model.tab?.id : nil
        let tabs = model.tabs
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppShellTokens.paddingXS) {
                ForEach(tabs) { tab in
                    if tab.kind == .extra, tab.id == tabs.first(where: { $0.kind == .extra })?.id {
                        Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 14).padding(.horizontal, AppShellTokens.paddingXS)
                    }
                    FeatureTabButton(label: tab.label, isSelected: tab.id == picked, isMissing: tab.isMissing) { model.pick(tab: tab.id) }
                }
                if let file = model.looseFile {
                    FeatureTabButton(label: file, isSelected: true, isMissing: false) {}
                }
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingS)
        }
    }

    private func noticeLine(_ notice: FeaturesModel.Notice) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Image(systemName: notice.isError ? "exclamationmark.triangle" : "paperplane")
                .scaledFont(.system(size: 10))
            Text(notice.text)
                .scaledFont(.system(size: 11))
                .lineLimit(2)
            Spacer(minLength: 0)
            Button { model.notice = nil } label: { Image(systemName: "xmark").scaledFont(.system(size: 9)) }
                .buttonStyle(.plain)
                .help("Dismiss")
        }
        .foregroundStyle(notice.isError ? Color.red : AppShellTokens.secondaryInk)
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingXS)
        .background(Color.primary.opacity(0.04), in: Rectangle())
        .task(id: notice) {
            // A quiet line: it goes away by itself unless it reports a failure.
            guard !notice.isError else { return }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled, model.notice == notice { model.notice = nil }
        }
    }
}

struct FeatureTabButton: View {
    let label: String
    let isSelected: Bool
    let isMissing: Bool
    var size: CGFloat = 12
    let action: () -> Void

    var body: some View {
        Button(label, action: action)
            .buttonStyle(.plain)
            .scaledFont(.system(size: size, weight: isSelected ? .semibold : .regular))
            .foregroundStyle(isMissing ? AppShellTokens.tertiaryInk : (isSelected ? AppShellTokens.selectedInk : Color.primary))
            .lineLimit(1)
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, size >= 12 ? AppShellTokens.paddingS : AppShellTokens.paddingXS)
            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
            .help(isMissing ? "\(label): not written yet" : label)
    }
}

/// The header buttons' label: symbol and words, or the symbol alone in a narrow pane.
private struct HeaderLabelStyle: LabelStyle {
    let showsTitle: Bool

    func makeBody(configuration: Configuration) -> some View {
        if showsTitle {
            Label(configuration)
        } else {
            configuration.icon
        }
    }
}
