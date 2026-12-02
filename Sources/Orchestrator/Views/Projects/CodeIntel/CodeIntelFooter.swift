import AppKit
import OrchestratorCodeIntel
import OrchestratorUI
import SwiftUI

/// The sidebar's code intelligence line for the picked checkout: what its
/// index and language servers are doing, a click away from the details.
struct CodeIntelFooter: View {
    @ObservedObject var workspace: CodeWorkspace
    @State private var showsDetails = false

    var body: some View {
        let summary = CodeIntelSummary(workspace)
        Button { showsDetails.toggle() } label: {
            HStack(spacing: AppShellTokens.paddingM) {
                if summary.tone == .busy {
                    ProgressView().controlSize(.mini).frame(width: 7, height: 7)
                } else {
                    Circle().fill(summary.color).frame(width: 7, height: 7)
                }
                Text(summary.label)
                    .scaledFont(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                if !summary.detail.isEmpty {
                    Text("\u{00B7} \(summary.detail)")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up")
                    .scaledFont(.system(size: 8, weight: .semibold))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, AppShellTokens.paddingS)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                    .fill(Color.primary.opacity(showsDetails ? 0.10 : 0.06))
            )
            .contentShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.top, AppShellTokens.paddingXS)
        .help("Code intelligence for this checkout: completion's index and language servers")
        .solidPopover(isPresented: $showsDetails, arrowEdge: .top) {
            CodeIntelDetails(workspace: workspace)
        }
    }
}

/// The popover: the checkout's index (files, symbols, when, how long,
/// Rebuild) and each language server (version, state, its own indexing,
/// Restart, its log), and whether missing servers install themselves.
struct CodeIntelDetails: View {
    @ObservedObject var workspace: CodeWorkspace
    @AppStorage("codeIntel.autoInstallServers") private var autoInstall = true

    var body: some View {
        let index = workspace.index
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Code Intelligence")
                    .scaledFont(.system(size: 13, weight: .semibold))
                Text(workspace.root)
                    .scaledFont(.system(size: 10, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Divider()
            section("Index") {
                HStack(spacing: AppShellTokens.paddingS) {
                    Text(indexState(index.phase))
                        .scaledFont(.system(size: 11, weight: .medium))
                    Spacer()
                    Button("Rebuild") { index.reindex() }
                        .controlSize(.small)
                        .disabled(isIndexing(index.phase))
                }
                if case .indexing(let done, let total) = index.phase, total > 0 {
                    ProgressView(value: Double(done), total: Double(total))
                        .progressViewStyle(.linear)
                }
                if index.fileCount > 0 {
                    Text("\(index.fileCount.formatted()) files · \(index.symbolCount.formatted()) declarations")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                if let last = index.lastIndexed {
                    Text("Updated \(last.formatted(.relative(presentation: .named)))"
                         + (index.lastDuration.map { " · full pass took \(String(format: "%.1f", $0))s" } ?? ""))
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                }
            }
            section("Language servers") {
                if workspace.servers.isEmpty {
                    Text("A language's server starts the first time you open one of its files here.")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(workspace.servers) { server in
                    ServerRow(server: server)
                }
            }
            Divider()
            Toggle("Install missing language servers automatically", isOn: $autoInstall)
                .toggleStyle(.checkbox)
                .scaledFont(.system(size: 11))
                .help("TypeScript, Python, CSS, HTML, JSON, YAML, Bash and Dockerfile servers install with pnpm at pinned versions into Application Support, with install scripts off. Swift, Rust and Go use the ones on your Mac.")
        }
        .padding(AppShellTokens.paddingL)
        .frame(width: 380)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .scaledFont(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(AppShellTokens.tertiaryInk)
            content()
        }
    }

    private func indexState(_ phase: SymbolIndex.Phase) -> String {
        switch phase {
        case .idle: return "Not indexed yet"
        case .listing: return "Listing the checkout's files…"
        case .indexing(let done, let total): return "Indexing \(done.formatted()) of \(total.formatted()) files"
        case .ready: return "Up to date, watching for changes"
        case .failed(let why): return "Failed: \(why)"
        }
    }

    private func isIndexing(_ phase: SymbolIndex.Phase) -> Bool {
        switch phase {
        case .listing, .indexing: return true
        default: return false
        }
    }
}

/// One language server in the popover.
private struct ServerRow: View {
    @ObservedObject var server: LanguageServer

    var body: some View {
        let state = CodeIntelSummary.describe(server)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: AppShellTokens.paddingS) {
                if state.tone == .busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Circle().fill(color(state.tone)).frame(width: 7, height: 7)
                }
                Text(server.name).scaledFont(.system(size: 11, weight: .semibold))
                Text(state.text).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                Spacer()
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: server.logPath)) } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Open the server's log")
                Button { server.restart() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Restart \(server.name)")
            }
            if let info = server.serverInfo {
                Text(info).scaledFont(.system(size: 10, design: .monospaced)).foregroundStyle(AppShellTokens.tertiaryInk)
            }
            ForEach(server.work) { work in
                VStack(alignment: .leading, spacing: 2) {
                    Text([work.title, work.message].compactMap { $0 }.joined(separator: " · "))
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(2)
                    if let percentage = work.percentage {
                        ProgressView(value: Double(percentage), total: 100).progressViewStyle(.linear)
                    }
                }
            }
            switch server.state {
            case .unavailable(let why), .failed(let why):
                Text(why)
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(AppShellTokens.warningDot)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            default:
                EmptyView()
            }
        }
    }

    private func color(_ tone: CodeIntelSummary.Tone) -> Color {
        switch tone {
        case .idle: return AppShellTokens.tertiaryInk
        case .busy: return .accentColor
        case .ready: return AppShellTokens.successDot
        case .problem: return AppShellTokens.warningDot
        }
    }
}
