import AppKit
import Combine
import OrchestratorCore
import SwiftUI

/// Floating dictation bubble (superwhisper-style): a non-activating,
/// always-on-top, all-spaces panel that pops up next to the mouse pointer
/// whenever dictation starts — from ANY app — and while the assistant
/// speaks. Shows the liquid orb, the live input waveform, the partial
/// transcript / pipeline status, and the final verdict for a moment after
/// delivery, plus the mic-test waveform / verdict and the model-download
/// progress. This is THE voice status surface; the Assistant tab's bar
/// only keeps the mic button + device menu + a one-line hint.
///
/// Never steals focus (`.nonactivatingPanel`, `canBecomeKey = false`) so
/// the paste target in the other app keeps its first responder.
@MainActor
final class VoiceHUD {
    static let shared = VoiceHUD()

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var cancellables: Set<AnyCancellable> = []
    private let voice = AssistantVoiceController.shared
    private let narrator = NarratorActivity.shared

    private static let size = NSSize(width: 360, height: 96)
    /// How long the final "Sent: …" / error verdict stays up.
    private static let lingerSeconds: TimeInterval = 2.5

    private init() {}

    /// The bubble's window, for screenshots to leave out.
    var windowIDs: Set<CGWindowID> {
        guard let panel, panel.windowNumber > 0 else { return [] }
        return [CGWindowID(panel.windowNumber)]
    }

    /// Observe the pipeline; call once at app start.
    func start() {
        guard cancellables.isEmpty else { return }
        Log.info("VoiceHUD: started")
        voice.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.statusChanged(status) }
            .store(in: &cancellables)
        narrator.$isSpeaking
            .receive(on: DispatchQueue.main)
            .sink { [weak self] speaking in
                guard let self else { return }
                if speaking { self.show() } else if !self.voiceBusy { self.scheduleHide(after: 0.6) }
            }
            .store(in: &cancellables)
    }

    private var voiceBusy: Bool {
        switch voice.status {
        case .listening, .finalizing, .preparing, .testingMic: return true
        default: return false
        }
    }

    private func statusChanged(_ status: AssistantVoiceController.Status) {
        switch status {
        case .listening, .finalizing, .preparing, .testingMic:
            show()
        case .ready, .error:
            // Keep the verdict visible briefly, then fade unless speaking.
            if panel?.isVisible == true { scheduleHide(after: Self.lingerSeconds) }
        case .idle:
            scheduleHide(after: 0)
        }
    }

    private func show() {
        hideWork?.cancel()
        hideWork = nil
        let p = panel ?? makePanel()
        Log.info("VoiceHUD: show (visible=\(p.isVisible) alpha=\(p.alphaValue) status=\(voice.status) mouse=\(NSEvent.mouseLocation))")
        if !p.isVisible {
            p.setFrameOrigin(Self.origin(near: NSEvent.mouseLocation))
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                p.animator().alphaValue = 1
            }
        } else if p.alphaValue < 1 {
            // A fade-out was in flight when we were asked to show again —
            // snap back to opaque and re-front.
            p.animator().alphaValue = 1
            p.orderFrontRegardless()
        }
    }

    private func scheduleHide(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func hide() {
        guard let p = panel, p.isVisible else { return }
        if narrator.isSpeaking || voiceBusy { return }
        Log.info("VoiceHUD: hide")
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            p.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                if !(self.narrator.isSpeaking || self.voiceBusy) { p.orderOut(nil) }
                p.alphaValue = 1
            }
        })
    }

    /// Place the bubble just below-right of the pointer, clamped to the
    /// screen the pointer is on.
    private static func origin(near mouse: NSPoint) -> NSPoint {
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = mouse.x + 18
        var y = mouse.y - size.height - 18
        if x + size.width > bounds.maxX { x = mouse.x - size.width - 18 }
        if y < bounds.minY { y = mouse.y + 18 }
        x = max(bounds.minX, min(x, bounds.maxX - size.width))
        y = max(bounds.minY, min(y, bounds.maxY - size.height))
        return NSPoint(x: x, y: y)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: VoiceHUDView(voice: voice, narrator: narrator, notes: NoteTakingController.shared))
        panel = p
        return p
    }
}

/// The bubble's content.
private struct VoiceHUDView: View {
    @ObservedObject var voice: AssistantVoiceController
    @ObservedObject var narrator: NarratorActivity
    @ObservedObject var notes: NoteTakingController

    private let orbSize: CGFloat = 64

    private var isNotes: Bool { voice.sessionKind == .notes }

    /// A capture / capture failure from the last few seconds of a notes session.
    private var recentNotice: NoteTakingController.Notice? {
        guard isNotes, let n = notes.notice, Date().timeIntervalSince(n.at) < 6 else { return nil }
        return n
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let (mode, level) = orbState {
                    LiquidOrbView(mode: mode, level: level)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                } else {
                    Image(systemName: iconName)
                        .scaledFont(.system(size: 26, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .frame(width: orbSize, height: orbSize)
            // The orb is the stop button too.
            .contentShape(Circle())
            .onTapGesture { voice.stopListening() }

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .scaledFont(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                if voice.status == .listening || voice.status == .testingMic {
                    VoiceWaveform(levels: voice.levels)
                        .frame(height: 20)
                }
                Text(detail)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(detailStyle)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 360, height: 96, alignment: .leading)
        // A floating HUD: the system's Liquid Glass.
        .glassPanel(cornerRadius: 22)
        .animation(.spring(duration: 0.3), value: orbState?.0)
    }

    private var orbState: (OrbMode, Float)? {
        switch voice.status {
        case .listening, .testingMic: return (.listening, min(1, voice.levels.last ?? 0))
        case .finalizing: return (.listening, 0)
        default: break
        }
        if narrator.isSpeaking { return (.speaking, narrator.level) }
        return nil
    }

    private var iconName: String {
        switch voice.status {
        case .error: return "mic.slash"
        case .preparing: return "arrow.down.circle"
        default: return "checkmark.circle"
        }
    }

    private var iconColor: Color {
        if case .error = voice.status { return .orange }
        return .green
    }

    private var title: String {
        switch voice.status {
        case .listening: return isNotes ? "Taking notes" : "Listening"
        case .finalizing: return isNotes ? "Saving the note…" : "Transcribing…"
        case .preparing: return "Preparing speech models"
        case .testingMic: return "Mic test"
        case .error: return isNotes ? "Note-taking stopped" : "Dictation failed"
        case .ready, .idle: return narrator.isSpeaking ? "Assistant speaking" : "Done"
        }
    }

    private var detail: String {
        switch voice.status {
        case .listening where isNotes:
            if !voice.partialText.isEmpty { return voice.partialText }
            if let notice = recentNotice { return notice.text }
            return "Say \u{201C}screenshot 1\u{201D} or \u{201C}screenshot 2\u{201D} — ⇧⌥Space ends the note"
        case .listening:
            let heard = voice.liveTranscript
            return heard.isEmpty ? "Speak now — pauses are fine; ⌥Space or tap the orb to send" : heard
        case .finalizing:
            let heard = voice.liveTranscript
            return heard.isEmpty ? "Polishing the transcript…" : heard
        case .preparing(let d): return d
        case .testingMic: return "Speak now…"
        case .error(let m): return m
        case .ready, .idle: return voice.lastResult ?? ""
        }
    }

    private var detailStyle: AnyShapeStyle {
        switch voice.status {
        case .error: return AnyShapeStyle(Color.orange)
        case .listening where !voice.partialText.isEmpty: return AnyShapeStyle(.primary)
        case .listening where recentNotice?.isError == true: return AnyShapeStyle(Color.orange)
        case .listening where recentNotice != nil: return AnyShapeStyle(Color.green)
        case .listening where !voice.liveTranscript.isEmpty: return AnyShapeStyle(.primary)
        case .ready where !["Sent:", "Note saved"].contains(where: { (voice.lastResult ?? "Sent:").hasPrefix($0) }):
            return AnyShapeStyle(Color.orange)
        default: return AnyShapeStyle(.secondary)
        }
    }
}

/// Rolling RMS bars, newest at the right.
struct VoiceWaveform: View {
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            let count = max(1, AssistantVoiceController.maxLevels)
            let slot = size.width / CGFloat(count)
            let w = max(1.5, slot - 1.5)
            let midY = size.height / 2
            let offset = count - levels.count
            for (i, level) in levels.enumerated() {
                let x = CGFloat(i + offset) * slot
                let h = max(1.5, CGFloat(level) * size.height)
                context.fill(
                    Path(roundedRect: CGRect(x: x, y: midY - h / 2, width: w, height: h), cornerRadius: w / 2),
                    with: .color(Color.red.opacity(0.75))
                )
            }
        }
        .accessibilityLabel("Microphone input level")
    }
}
