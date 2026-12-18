import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The Treemap pane: header row (project name, scan status, Refresh,
/// Treemap toggle) over the canvas slot.
///
/// Model resolution: `TreemapStore.model(for:)` creates on first use,
/// which is a store mutation — so it is called from `.onAppear` /
/// `.onChange(of: root.id)` (effect hooks), never from `body`. The body
/// reads the resolved `@State` model and renders a `ProgressView` for the
/// one frame before `onAppear` fires.
struct ProjectTreemapPane: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    /// Resolved in `.onAppear` / `.onChange(of: root.id)` — see the note
    /// above. Never assigned from `body`.
    @State private var model: ProjectTreemapModel?

    /// The pane takes focus on appear so both Command-R and Escape reach it
    /// without the user having to click the canvas first.
    @FocusState private var canvasFocused: Bool

    /// Transient failure notice for a file click — set only when no IntelliJ
    /// IDEA could be reached at all. Cleared by `ActionToast.scheduleDismiss`.
    @State private var toast: String?

    var body: some View {
        // The ribbon stays at the right while the treemap shows (its
        // Treemap icon selected; `ProjectContentPane.withRibbon`), so it is
        // turned off where it was turned on.
        pane
    }

    private var pane: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .bottomTrailing) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentSheet()
                    .padding([.horizontal, .bottom], AppShellTokens.paddingM)
                if let toast {
                    ActionToast(
                        text: toast,
                        icon: "exclamationmark.triangle.fill",
                        iconColor: .orange
                    )
                    .padding(AppShellTokens.paddingL)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .focusable()
        .focused($canvasFocused)
        .onKeyPress(.escape) {
            // Escape zooms out one level and stops there. At the root
            // `zoomOut()` does nothing, and we still swallow the key: it
            // must never reach anything that would close the pane or clear
            // the sidebar's selection.
            model?.zoomOut()
            return .handled
        }
        .onAppear {
            resolveModel()
            canvasFocused = true
        }
        .onChange(of: root.id) { _, _ in resolveModel() }
    }

    // MARK: Effects

    /// Resolve (creating if needed) this project's model and kick off a
    /// rescan. Called from effect hooks only. Every appearance of the pane
    /// for a project starts a scan; the previous tree stays on screen until
    /// the new one lands.
    private func resolveModel() {
        let resolved = state.treemap.model(for: root)
        model = resolved
        resolved.refresh()
    }

    /// Open a clicked file in the running IntelliJ IDEA.
    ///
    /// Called from `TreemapCanvas`'s tap closure — an event handler, never
    /// `body`. The opener probes ports and may spawn the Toolbox launcher, so
    /// it has to stay off the render path (CLAUDE.md, "Render-cycle safety");
    /// the `Task` also keeps the click from blocking the main thread while the
    /// probes run.
    private func open(_ node: TreemapNode, in model: ProjectTreemapModel) {
        let absolute = (model.rootPath as NSString).appendingPathComponent(node.path)
        Task {
            let outcome = await IntelliJOpener.open(absolutePath: absolute, projectRoot: model.rootPath)
            guard outcome == .unavailable else { return }
            toast = IntelliJOpener.unavailableMessage
            ActionToast.scheduleDismiss(current: $toast)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            if let model {
                TreemapBreadcrumb(model: model)
            } else {
                Text(root.displayTitle)
                    .scaledFont(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            Menu("Exclusions") {
                // Each item seeds the file if it is missing, then hands it to
                // the default editor — both are side effects, so both sit in
                // a Button action, never in `body`.
                Button("Edit Global Exclusions\u{2026}") {
                    let path = TreemapExclusions.ensureGlobalFile()
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                }
                Button("Edit Project Exclusions\u{2026}") {
                    guard let model else { return }
                    let path = TreemapExclusions.ensureProjectFile(projectRoot: model.rootPath)
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Edit the treemap's exclusion lists")
            Spacer()
            statusLabel
            Button {
                model?.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .scaledFont(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r", modifiers: .command)
            .help("Rescan the project (\u{2318}R)")
            // The treemap toggle (\u{2325}\u{2318}T) is the ribbon's, at the
            // pane's right; the shortcut is View ▸ Treemap.
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch model?.status {
        case .scanning:
            HStack(spacing: AppShellTokens.paddingXS) {
                if let fraction = model?.progress?.fraction {
                    ProgressView(value: fraction)
                        .controlSize(.small)
                        .frame(width: 80)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(model?.progress?.label ?? "Scanning\u{2026}")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        case .idle(let files, let lines):
            Text("\(files) files \u{00B7} \(TreemapLayout.formatLines(lines)) lines")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
        case .unreadable, .none:
            EmptyView()
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let model {
            switch model.status {
            case .unreadable(let path):
                centred {
                    Text("Can't read \(path).")
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
            case .scanning where model.tree == nil:
                centred {
                    VStack(spacing: AppShellTokens.paddingM) {
                        if let fraction = model.progress?.fraction {
                            ProgressView(value: fraction)
                                .frame(width: 220)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(model.progress?.label ?? "Scanning\u{2026}")
                            .scaledFont(.system(size: 12))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .monospacedDigit()
                    }
                }
            default:
                if model.isEmpty {
                    centred { emptyState(projectName: model.projectName) }
                } else {
                    TreemapCanvas(
                        model: model,
                        root: root,
                        onFileClick: { node in open(node, in: model) },
                        showToast: { message in
                            toast = message
                            ActionToast.scheduleDismiss(current: $toast)
                        }
                    )
                }
            }
        } else {
            centred {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func emptyState(projectName: String) -> some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Text("Nothing to draw \u{2014} every file in \(projectName) is excluded or binary.")
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Edit Exclusions\u{2026}") {
                let path = TreemapExclusions.ensureGlobalFile()
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            }
        }
    }

    private func centred<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
