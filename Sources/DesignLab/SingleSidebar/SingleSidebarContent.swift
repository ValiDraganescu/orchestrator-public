import SwiftUI
import OrchestratorUI

/// Content pane of the single-sidebar prototype: a terminal stand-in for
/// the selected row, now spanning the width the projects column used.
struct SingleSidebarContent: View {
    @ObservedObject var model: SingleSidebarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(line.color)
                }
            }
            .padding(AppShellTokens.paddingL)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .overlay(alignment: .bottomTrailing) {
            if let action = model.lastAction {
                ActionToast(text: action)
                    .padding(AppShellTokens.paddingL)
                    .transition(.opacity)
            }
        }
        .onChange(of: model.lastAction) { _, value in
            guard value != nil else { return }
            ActionToast.scheduleDismiss(current: Binding(get: { model.lastAction }, set: { model.lastAction = $0 }))
        }
    }

    private var title: String { model.selectedAgent?.name ?? model.selection ?? model.project.name }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Text(title).font(.system(size: 12, weight: .semibold))
            Text("\u{00B7}").foregroundStyle(.tertiary)
            Text(model.selectedAgent == nil ? "Terminal" : "Claude Code")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if let agent = model.selectedAgent, let wt = model.project.worktree(agent.worktreeID), !wt.isMain {
                Chip(label: wt.name, color: wt.color ?? .secondary, icon: "arrow.triangle.branch", size: .compact)
            }
            Spacer()
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, 7)
    }

    private var lines: [(text: String, color: Color)] {
        guard let agent = model.selectedAgent else {
            return [("$ ls", .primary), ("Package.swift  Sources  Tests  docs", .secondary)]
        }
        var out: [(String, Color)] = [
            ("\u{2733} Claude Code \u{00B7} \(model.project.name)", .secondary),
            ("> pick up where we left off on \(agent.name)", .primary),
        ]
        switch agent.activity {
        case .needsInput(let reason): out.append(("\u{26A0}\u{FE0E} \(reason)", .orange))
        case .working: out.append(("\u{2026} working", .secondary))
        case .finished: out.append(("\u{2713} done \u{2014} waiting for your next prompt", .green))
        case .none: break
        }
        return out
    }
}

/// Bottom pane stand-in (Channel / Run Sessions).
struct SingleSidebarChannelPane: View {
    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingL) {
                Label("Channel", systemImage: "bubble.left.and.bubble.right")
                    .font(.system(size: 11, weight: .semibold))
                Label("Run Sessions", systemImage: "play.rectangle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Text("No channel traffic yet")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }
}
