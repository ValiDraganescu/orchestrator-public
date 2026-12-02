import SwiftUI
import OrchestratorUI

/// Visual reference for `AppShellLayout`. Shows a screenshot-style
/// diagram of the slots so we can spot regressions in chrome metrics
/// (top-bar height, divider weight, bottom-bar height) without
/// launching the real app.
struct LayoutGallery: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("AppShellLayout")
                    .font(.title2)
                    .bold()
                Text("Five slots: top bar (title + optional trailing), sidebar, content, info pane, bottom bar. Each slot is independently overridable; `EmptyView` overloads let callers omit any of them.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                slotDiagram
                Text("Live preview")
                    .font(.headline)
                LayoutPreviewPanel()
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                    )
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
        }
    }

    private var slotDiagram: some View {
        VStack(spacing: 0) {
            slotBox(label: "Top bar", height: 36, color: .blue)
            HStack(spacing: 0) {
                slotBox(label: "Sidebar", height: 200, width: 160, color: .purple)
                VStack(spacing: 0) {
                    slotBox(label: "Content", height: 130, color: .green)
                    slotBox(label: "Info pane", height: 70, color: .orange)
                }
            }
            slotBox(label: "Bottom bar", height: 40, color: .pink)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.4), lineWidth: 1)
        )
    }

    private func slotBox(label: String, height: CGFloat, width: CGFloat? = nil, color: Color) -> some View {
        Text(label)
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .background(color.opacity(0.25))
            .overlay(Rectangle().stroke(color.opacity(0.6), lineWidth: 1))
    }
}

/// Self-contained mini `AppShellLayout` so we can see real chrome
/// rendering inside the gallery page without leaving the window.
private struct LayoutPreviewPanel: View {
    @State private var tab: PreviewTab = .one

    enum PreviewTab: String, CaseIterable, Hashable {
        case one, two

        var item: AppShellTabItem<PreviewTab> {
            AppShellTabItem(tab: self, label: rawValue.capitalized, icon: self == .one ? "1.circle" : "2.circle")
        }
    }

    var body: some View {
        AppShellLayout(
            title: "Preview",
            sidebarWidth: AppShellSidebarWidth(min: 120, ideal: 140, max: 180),
            infoMinHeight: 40,
            infoIdealHeight: 60
        ) {
            List {
                Text("Item A")
                Text("Item B")
            }
            .listStyle(.sidebar)
        } content: {
            VStack {
                Text("Content")
                    .font(.headline)
                Text("Selected tab: \(tab.rawValue)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppShellTokens.contentBackground, in: Rectangle())
        } info: {
            Text("Info pane")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppShellTokens.panelBackground, in: Rectangle())
        } bottomBar: {
            AppShellTabsBar(
                items: PreviewTab.allCases.map(\.item),
                selection: $tab
            )
        }
    }
}
