import AppKit
import AVFoundation
import AVKit
import SwiftUI
import OrchestratorCore

/// The file viewer's video player: AVKit's floating controls (scrubbing,
/// volume, full screen, Picture in Picture) plus frame stepping, speeds
/// 0.5×–2×, pinch to magnify and Live Text on a paused frame. The ⋯ menu
/// adds Loop, Copy Frame and Save Frame as PNG (beside the video, never
/// overwriting). Paused until played; leaving the file pauses it and coming
/// back resumes where it was (`MediaPlayback`).
struct VideoPlayerPreview: NSViewRepresentable {
    let url: URL
    let version: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.showsFrameSteppingButtons = true
        view.allowsPictureInPicturePlayback = true
        view.allowsMagnification = true
        view.allowsVideoFrameAnalysis = true
        view.speeds = SpeedMenu.rates.map { AVPlaybackSpeed(rate: $0, localizedName: SpeedMenu.label($0)) }
        view.player = context.coordinator.playback.player
        view.actionPopUpButtonMenu = context.coordinator.makeMenu()
        context.coordinator.view = view
        context.coordinator.load(url, version: version)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        context.coordinator.load(url, version: version)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.playback.stop()
        view.player = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSMenuDelegate {
        let playback = MediaPlayback()
        weak var view: AVPlayerView?
        private var loaded: (url: URL, version: Int)?
        private weak var loopItem: NSMenuItem?

        func load(_ url: URL, version: Int) {
            guard loaded?.url != url || loaded?.version != version else { return }
            loaded = (url, version)
            playback.load(url)
        }

        func makeMenu() -> NSMenu {
            let menu = NSMenu()
            menu.delegate = self
            let loop = menu.addItem(withTitle: "Loop", action: #selector(toggleLoop), keyEquivalent: "")
            loop.target = self
            loopItem = loop
            menu.addItem(.separator())
            menu.addItem(withTitle: "Copy Frame", action: #selector(copyFrame), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Save Frame as PNG", action: #selector(saveFrame), keyEquivalent: "").target = self
            return menu
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            loopItem?.state = playback.loops ? .on : .off
        }

        @objc private func toggleLoop() {
            playback.loops.toggle()
        }

        @objc private func copyFrame() {
            Task {
                guard let image = await frame() else { return NSSound.beep() }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }
        }

        /// `<name> frame 0m42.5s.png` beside the video, numbered if taken.
        @objc private func saveFrame() {
            guard let url = loaded?.url else { return }
            let time = playback.currentTime
            Task {
                guard let image = await frame(), let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return NSSound.beep() }
                let stamp = String(format: "%dm%04.1fs", Int(time) / 60, time.truncatingRemainder(dividingBy: 60))
                let base = url.deletingPathExtension().lastPathComponent + " frame " + stamp
                let folder = url.deletingLastPathComponent()
                var target = folder.appendingPathComponent(base + ".png")
                var n = 2
                while FileManager.default.fileExists(atPath: target.path) {
                    target = folder.appendingPathComponent("\(base) \(n).png")
                    n += 1
                }
                do {
                    try png.write(to: target, options: .withoutOverwriting)
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                } catch {
                    NSSound.beep()
                }
            }
        }

        /// The exact frame on screen, at full size.
        private func frame() async -> NSImage? {
            guard let url = loaded?.url else { return nil }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let time = CMTime(seconds: playback.currentTime, preferredTimescale: 600)
            guard let image = try? await generator.image(at: time).image else { return nil }
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
    }
}
