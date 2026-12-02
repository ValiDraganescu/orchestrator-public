import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The toolbar's Downloads popover, after Safari's: paste a YouTube link (one
/// already on the clipboard is filled in), pick MP3 (the default) or MP4,
/// see and change where that format is saved, Download; the downloads, running
/// and finished, are listed under it (`YouTubeDownloadsList`), so a started one
/// stays in view.
struct YouTubeDownloadPopover: View {
    @ObservedObject var downloads: YouTubeDownloads
    @ObservedObject var store: AudioPlaylistStore

    @State private var link = ""
    @FocusState private var linkFocused: Bool

    private var url: URL? { YouTubeDownload.videoURL(from: link) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            form
                .padding(AppShellTokens.paddingL)
            if !downloads.jobs.isEmpty {
                Divider()
                YouTubeDownloadsList(downloads: downloads, store: store)
            }
        }
        .frame(width: 440)
        .onAppear {
            if let copied = NSPasteboard.general.string(forType: .string), YouTubeDownload.videoURL(from: copied) != nil {
                link = copied.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            linkFocused = true
        }
    }

    private var form: some View {
        let format = downloads.format
        let folder = downloads.folder(format)
        return VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack {
                Text("Download from YouTube")
                    .scaledFont(.system(size: 13, weight: .semibold))
                Spacer()
                Picker("Format", selection: $downloads.format) {
                    Text("MP3").tag(YouTubeDownload.Format.audio)
                    Text("MP4").tag(YouTubeDownload.Format.video)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("MP3: the audio only. MP4: the video.")
            }
            HStack(spacing: AppShellTokens.paddingS) {
                TextField("Paste a YouTube link", text: $link)
                    .textFieldStyle(.roundedBorder)
                    .scaledFont(.system(size: 12))
                    .focused($linkFocused)
                    .onSubmit(download)
                Button("Download", action: download)
                    .keyboardShortcut(.defaultAction)
                    .disabled(url == nil)
            }
            if !link.trimmingCharacters(in: .whitespaces).isEmpty, url == nil {
                Text("That isn't a link to a YouTube video.")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(.orange)
            }
            HStack(spacing: AppShellTokens.paddingXS) {
                Image(systemName: "folder")
                    .scaledFont(.system(size: 10.5))
                Text("Saves to \(Self.display(folder))")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder)
                Button("Change…") { downloads.chooseFolder(for: format) }
                    .buttonStyle(.link)
                let standard = YouTubeDownloads.defaultFolder(format)
                if folder != standard {
                    Button("Use \((standard as NSString).lastPathComponent)") { downloads.setFolder(standard, for: format) }
                        .buttonStyle(.link)
                }
            }
            .scaledFont(.system(size: 11))
            .foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private func download() {
        guard let url else { return }
        downloads.start(url)
        link = ""
    }

    /// `~/Music` rather than the full home path.
    static func display(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

/// The toolbar's Downloads button: an arrow, a ring filling with the running
/// downloads' progress (a spinner while none reports a fraction yet), a dot
/// when one failed. Opens `YouTubeDownloadPopover`.
struct DownloadsButton: View {
    @ObservedObject var downloads: YouTubeDownloads
    @ObservedObject var store: AudioPlaylistStore
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            ZStack {
                if let progress {
                    Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: max(0.02, progress))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "arrow.down")
                        .scaledFont(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                } else if running {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.down.circle")
                        .scaledFont(.system(size: 15))
                }
            }
            .frame(width: 18, height: 18)
            .overlay(alignment: .topTrailing) {
                if failed {
                    Circle().fill(Color.orange).frame(width: 6, height: 6).offset(x: 2, y: -1)
                }
            }
            .contentShape(Circle())
        }
        // The system's glass button, round, beside Add.
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .foregroundStyle(AppShellTokens.secondaryInk)
        .help(running ? "Downloads: \(runningCount) running" : "Download from YouTube")
        .solidPopover(isPresented: $open, arrowEdge: .bottom) {
            YouTubeDownloadPopover(downloads: downloads, store: store)
        }
    }

    private var runningJobs: [YouTubeDownloads.Job] { downloads.jobs.filter(\.isRunning) }
    private var running: Bool { !runningJobs.isEmpty }
    private var runningCount: Int { runningJobs.count }
    private var failed: Bool {
        downloads.jobs.contains { if case .failed = $0.state { true } else { false } }
    }

    /// The mean progress of the running downloads, once one reports it.
    private var progress: Double? {
        let fractions = runningJobs.compactMap { job -> Double? in
            switch job.state {
            case .downloading(let fraction): return fraction
            case .converting: return 1
            default: return nil
            }
        }
        guard !fractions.isEmpty else { return nil }
        return fractions.reduce(0, +) / Double(fractions.count)
    }
}
