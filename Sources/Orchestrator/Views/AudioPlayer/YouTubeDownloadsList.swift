import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The downloads in the Downloads popover, Safari-style: a file glyph, the
/// title, and under it a progress bar or the outcome; Play and Reveal on a
/// finished one, Clear to drop the finished ones.
struct YouTubeDownloadsList: View {
    @ObservedObject var downloads: YouTubeDownloads
    @ObservedObject var store: AudioPlaylistStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(downloads.jobs.enumerated()), id: \.element.id) { index, job in
                        if index > 0 { Divider().padding(.leading, 52) }
                        row(job)
                    }
                }
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            if downloads.jobs.contains(where: { !$0.isRunning }) {
                Divider()
                HStack {
                    Spacer()
                    Button("Clear") { downloads.clearFinished() }
                        .controlSize(.small)
                }
                .padding(.horizontal, AppShellTokens.paddingL)
                .padding(.vertical, AppShellTokens.paddingS)
            }
        }
    }

    private func row(_ job: YouTubeDownloads.Job) -> some View {
        HStack(spacing: AppShellTokens.paddingM) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: job.format == .audio ? "music.note" : "film")
                    .scaledFont(.system(size: 15))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.07)))
                badge(job.state)
                    .offset(x: 4, y: 4)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(job.title ?? job.url.absoluteString)
                    .scaledFont(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(job.url.absoluteString)
                status(job)
            }
            Spacer(minLength: AppShellTokens.paddingS)
            actions(job)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
    }

    @ViewBuilder
    private func badge(_ state: YouTubeDownloads.Job.State) -> some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .green)
                .scaledFont(.system(size: 12))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .orange)
                .scaledFont(.system(size: 12))
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func status(_ job: YouTubeDownloads.Job) -> some View {
        let kind = job.format.fileExtension.uppercased()
        switch job.state {
        case .starting:
            caption("\(kind) · Starting…")
        case .installing:
            caption("\(kind) · Getting yt-dlp and ffmpeg ready (first time only)…")
        case .downloading(let fraction):
            HStack(spacing: AppShellTokens.paddingS) {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                caption("\(Int(fraction * 100))%")
                    .frame(width: 32, alignment: .trailing)
            }
        case .converting:
            caption(job.format == .audio ? "MP3 · Converting…" : "MP4 · Merging audio and video…")
        case .done(_, let path):
            caption("\(kind) · \(YouTubeDownloadPopover.display((path as NSString).deletingLastPathComponent))")
        case .failed(let message):
            Text(message)
                .scaledFont(.system(size: 11))
                .foregroundStyle(.orange)
                .lineLimit(2)
                .help(message)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func actions(_ job: YouTubeDownloads.Job) -> some View {
        HStack(spacing: AppShellTokens.paddingXS) {
            if case .done(let track, let path) = job.state {
                if let track, store.playlist.track(track) != nil {
                    iconButton("play.circle.fill", help: "Play") { store.play(track) }
                }
                iconButton("magnifyingglass.circle.fill", help: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            if !job.isRunning {
                iconButton("xmark.circle.fill", help: "Remove from the List") { downloads.dismiss(job.id) }
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 16))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 11).monospacedDigit())
            .foregroundStyle(AppShellTokens.secondaryInk)
            .lineLimit(1)
    }
}
