import AppKit
import AVFoundation
import ImageIO
import OrchestratorUI
import SwiftUI

/// What the agent proposes, between the player and the timeline: one card per picture, video or sound, each
/// opening a larger look with "Use This", which types the pick into the agent's prompt (the agent brings it
/// in; the tab never changes the video). Put Away hides this proposal until the agent makes another.
struct VideoProposalStrip: View {
    @ObservedObject var studio: VideoStudio
    let proposal: VideoProposal
    @StateObject private var sound = VideoProposalSound()

    static let height: CGFloat = 176

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingM) {
                Image(systemName: "sparkles.rectangle.stack")
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(proposal.note.flatMap { $0.isEmpty ? nil : "The agent proposes \($0)" } ?? "The agent proposes")
                    .scaledFont(.system(.callout, weight: .semibold))
                    .lineLimit(1)
                    .help(proposal.note.flatMap { $0.isEmpty ? nil : "The agent proposes \($0)" } ?? "The agent proposes")
                Text("Pick one to tell the agent")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Put Away") { sound.stop(); studio.dismissProposal() }
                    .buttonStyle(.borderless)
                    .scaledFont(.caption)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: AppShellTokens.paddingM) {
                    ForEach(proposal.items) { item in
                        VideoProposalCard(item: item, sound: sound) { studio.choose(item) }
                    }
                }
            }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .frame(height: Self.height)
        .contentSheet()
        .onDisappear { sound.stop() }
    }
}

/// One proposed thing: its picture (or a sound's wave symbol), its number, name and licence. A click opens the
/// larger look; a sound plays from its button.
private struct VideoProposalCard: View {
    let item: VideoProposal.Item
    @ObservedObject var sound: VideoProposalSound
    let use: () -> Void
    @State private var looking = false

    private static let size = CGSize(width: 168, height: 95)

    var body: some View {
        Button { looking = true } label: { card }
            .buttonStyle(.plain)
            .accessibilityLabel("Proposal \(item.n): \(item.name)")
            .accessibilityHint(item.details)
            // A sound plays from its own button, over the card (a button inside a button gets no clicks).
            .overlay(alignment: .top) {
                if item.isSound, let path = item.preview {
                    VideoProposalPlay(path: path, sound: sound, size: 36)
                        .frame(width: Self.size.width, height: Self.size.height)
                }
            }
            .help("\(item.ref)\n\(item.details)")
            .contextMenu {
                Button("Use This") { use() }
                Button("Look Closer") { looking = true }
            }
            .solidPopover(isPresented: $looking, arrowEdge: .top) {
                VideoProposalLook(item: item, sound: sound) { looking = false; sound.stop(); use() }
            }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack(alignment: .topLeading) {
                VideoProposalPreview(item: item, sound: sound, size: Self.size, playable: false)
                Text("\(item.n)")
                    .scaledFont(.system(size: 11, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.yellow, in: RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall))
                    .padding(AppShellTokens.paddingXS)
            }
            Text(item.name)
                .scaledFont(.caption)
                .lineLimit(1)
            Text(item.details)
                .scaledFont(.caption2)
                .foregroundStyle(item.creditRequired == true ? AppShellTokens.warningDot : AppShellTokens.secondaryInk)
                .lineLimit(1)
        }
        .frame(width: Self.size.width)
        .contentShape(Rectangle())
    }
}

/// The larger look: the picture as big as the thumbnail allows (or the sound with play), what it is, where it
/// is from, its licence, and Use This.
private struct VideoProposalLook: View {
    let item: VideoProposal.Item
    @ObservedObject var sound: VideoProposalSound
    let use: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            VideoProposalPreview(item: item, sound: sound, size: CGSize(width: 440, height: item.isSound ? 110 : 248))
            Text("\(item.n). \(item.name)")
                .scaledFont(.system(.headline))
                .lineLimit(2)
            if let by = item.by, !by.isEmpty {
                Text("by \(by)").scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
            }
            Text(item.details)
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
            if item.creditRequired == true {
                Text("Its licence asks for a credit in the video or its description; the agent adds it to the credits.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.warningDot)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let page = item.page, let url = URL(string: page), url.scheme?.hasPrefix("http") == true {
                    Link("Open Its Page", destination: url).scaledFont(.callout)
                }
                Spacer()
                Button("Use This", action: use)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppShellTokens.paddingL)
        .frame(width: 464)
    }
}

/// A picture's thumbnail, loaded off main and fitted; a sound's play button over a wave symbol.
private struct VideoProposalPreview: View {
    let item: VideoProposal.Item
    @ObservedObject var sound: VideoProposalSound
    let size: CGSize
    /// Draws the play button itself (the larger look); a card lays its own over it.
    var playable = true
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.85)
            if item.isSound {
                Image(systemName: "waveform")
                    .scaledFont(.system(size: size.height * 0.35))
                    .foregroundStyle(.white.opacity(0.25))
                if playable, let path = item.preview {
                    VideoProposalPlay(path: path, sound: sound, size: min(36, size.height * 0.4))
                }
            } else if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if item.preview == nil {
                Text("No preview").scaledFont(.caption2).foregroundStyle(.white.opacity(0.6))
            }
            if item.kind == "video" {
                Image(systemName: "video.fill")
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall))
                    .padding(AppShellTokens.paddingXS)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
        .task(id: item.preview) {
            guard !item.isSound, let path = item.preview else { return }
            let longest = max(size.width, size.height) * 2
            image = await Task.detached { Self.thumbnail(path, longest: longest) }.value
        }
    }

    nonisolated private static func thumbnail(_ path: String, longest: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: Int(longest)]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Play / stop for a proposed sound.
private struct VideoProposalPlay: View {
    let path: String
    @ObservedObject var sound: VideoProposalSound
    let size: CGFloat

    var body: some View {
        Button { sound.toggle(path) } label: {
            Image(systemName: sound.playing == path ? "stop.circle.fill" : "play.circle.fill")
                .scaledFont(.system(size: size))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(sound.playing == path ? "Stop" : "Play")
        .help(sound.playing == path ? "Stop" : "Play")
    }
}

/// Plays one proposed sound at a time (an `AVPlayer`, like the tab's own), and pauses the video while it does.
@MainActor
final class VideoProposalSound: ObservableObject {
    @Published private(set) var playing: String?
    private let player = AVPlayer()
    private var end: NSObjectProtocol?

    func toggle(_ path: String) {
        if playing == path { stop(); return }
        VideoStudio.shared.player.pause()
        let item = AVPlayerItem(url: URL(fileURLWithPath: path))
        if let end { NotificationCenter.default.removeObserver(end) }
        end = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playing = nil }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        playing = path
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = nil
    }
}
