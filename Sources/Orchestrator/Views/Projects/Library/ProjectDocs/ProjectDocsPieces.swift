import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// A page's left column: a fixed-width list of rows beside the content.
struct DocsSideList<Rows: View>: View {
    var width: CGFloat = 230
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) { rows() }
                .padding(AppShellTokens.paddingM)
        }
        .frame(width: width)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }
}

/// One row of a docs list: a title, a quieter line under it, selected or not.
struct DocsListRow: View {
    let title: String
    var detail: String = ""
    var isSelected = false
    var isDimmed = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isDimmed ? AppShellTokens.secondaryInk : Color.primary)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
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

/// A line of quiet text where a page has nothing to show.
struct DocsHint: View {
    let text: String

    var body: some View {
        Text(text)
            .scaledFont(.system(size: 12))
            .foregroundStyle(AppShellTokens.secondaryInk)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The width and colours an HTML page is shown in (design screens, how it works).
struct DocsPageOptionsBar: View {
    @ObservedObject var navigation: ProjectDocsNavigation
    var showsWidth = true

    var body: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            if showsWidth {
                Picker("Width", selection: $navigation.designWidth) {
                    ForEach(DocsContentWidth.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Picker("Colours", selection: $navigation.pageTheme) {
                Text("Auto").tag(DocsTheme.system)
                Text("Light").tag(DocsTheme.light)
                Text("Dark").tag(DocsTheme.dark)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .controlSize(.small)
    }
}
