import AVKit
import OrchestratorCore
import OrchestratorVideo
import OrchestratorUI
import SwiftUI

/// The right side of the Video tab: the player, the line that says what is
/// on screen, and the timeline.
struct VideoStage: View {
    @ObservedObject var studio: VideoStudio
    /// Type a moment into the agent's prompt.
    let point: (String) -> Void

    /// The stage's height (measured outside its content, which would grow with what it holds).
    @State private var height: CGFloat = 0

    /// The timeline as tall as its lanes ask, unless that would leave the player under `leastPlayer`: then
    /// shorter, down to its own least (the picture row first, then the lanes scroll inside it).
    private var timelineHeight: CGFloat {
        // A video with scenes has their row under the ruler.
        let scenes = studio.view == .video && studio.edit?.hasScenes == true ? VideoTimelineNSView.sceneRowHeight : 0
        let wanted = 198 + scenes + (studio.layerLanes > 0 ? CGFloat(studio.layerLanes) * 17 + 8 : 0)
        guard height > 0 else { return wanted }
        let strip = studio.proposal == nil ? 0 : VideoProposalStrip.height + AppShellTokens.paddingM
        let room = height - Self.transportAndGaps - strip - Self.leastPlayer
        return max(Self.leastTimeline + scenes, min(wanted, room))
    }

    private static let leastPlayer: CGFloat = 120
    /// The ruler, a 30pt picture row, sound, words, blurs and one lane.
    private static let leastTimeline: CGFloat = 175
    /// The transport row with its padding, the sheet's bottom padding and the gap above the sheet.
    private static let transportAndGaps: CGFloat = 70

    var body: some View {
        GeometryReader { geo in
            stage.onChange(of: geo.size.height, initial: true) { _, h in height = h }
        }
    }

    private var stage: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            ZStack {
                VideoSurface(player: studio.player)
                    .onTapGesture { studio.togglePlay() }
                    .accessibilityLabel("Video")
                // Right-click on the picture: what is there, to tell the agent about.
                VideoPictureMenu(studio: studio)
                if let problem = studio.problem {
                    Text(problem)
                        .scaledFont(.callout)
                        .multilineTextAlignment(.center)
                        .padding(AppShellTokens.paddingL)
                        .frame(maxWidth: 380)
                        .background(AppShellTokens.popoverBackground, in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black, in: Rectangle())
            .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusSheet, style: .continuous))
            .overlay(alignment: .top) { if studio.shownVersion != nil { VideoVersionBanner(studio: studio).padding(AppShellTokens.paddingM) } }

            if let proposal = studio.proposal {
                VideoProposalStrip(studio: studio, proposal: proposal)
            }

            VStack(spacing: 0) {
                VideoTransport(studio: studio, point: point)
                    .padding(.horizontal, AppShellTokens.paddingL)
                    .padding(.vertical, AppShellTokens.paddingM)
                VideoTimeline(studio: studio)
                    // Each lane of layers adds a row; the player gives way, down to its least.
                    .frame(height: timelineHeight)
                    .padding(.bottom, AppShellTokens.paddingM)
            }
            .contentSheet()
        }
    }
}

/// The picture, no controls of its own: the transport below drives it.
private struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}

/// Over the picture, for the right-click only: lists what is drawn under the
/// pointer at this moment (the layers, topmost first, and the clip) and the
/// spot itself, each to tell the agent about. Every other click goes through
/// to the picture (play / pause).
private struct VideoPictureMenu: NSViewRepresentable {
    let studio: VideoStudio

    func makeNSView(context: Context) -> VideoPictureMenuView { VideoPictureMenuView(studio: studio) }
    func updateNSView(_ view: VideoPictureMenuView, context: Context) {}
}

final class VideoPictureMenuView: NSView {
    private weak var studio: VideoStudio?

    init(studio: VideoStudio) {
        self.studio = studio
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let secondary = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        return secondary ? super.hitTest(point) : nil
    }

    /// The picture's rect in this view (it is fitted, letterboxed) and the canvas.
    private func canvasPoint(_ point: NSPoint) -> CGPoint? {
        guard let size = studio?.edit?.size, size.count == 2, size[0] > 0, size[1] > 0 else { return nil }
        let canvas = CGSize(width: size[0], height: size[1])
        let scale = min(bounds.width / canvas.width, bounds.height / canvas.height)
        let shown = CGRect(x: (bounds.width - canvas.width * scale) / 2, y: (bounds.height - canvas.height * scale) / 2,
                           width: canvas.width * scale, height: canvas.height * scale)
        guard shown.contains(point) else { return nil }
        return CGPoint(x: (point.x - shown.minX) / scale, y: (point.y - shown.minY) / scale)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let studio, let edit = studio.edit, let spot = canvasPoint(convert(event.locationInWindow, from: nil)) else { return nil }
        let t = studio.time
        var targets: [(VideoReference, String)] = []
        if let scene = studio.scene {
            let painter = VideoPainter(scene: scene)
            var seen = Set<Int>()
            for item in painter.items(at: spot, time: t) {
                if item.isMain {
                    if let piece = studio.reel.pieces.first(where: { $0.clip == item.index && $0.at <= t && t < $0.at + $0.length }) {
                        targets.append((.clip(piece), "film.stack"))
                    }
                } else if seen.insert(item.index).inserted, edit.allLayers.indices.contains(item.index) {
                    let layer = edit.allLayers[item.index]
                    targets.append((.layer(item.index), VideoReference.symbol(kind: layer.kind, follow: layer.follow == true)))
                }
            }
        } else if let piece = studio.reel.piece(at: t) {
            targets.append((.clip(piece), "film.stack"))
        }
        if edit.hasScenes, let span = edit.scene(at: t) { targets.append((.scene(span.name), "rectangle.split.3x1")) }
        targets.append((.spot(spot, time: t), "scope"))
        let menu = NSMenu()
        for (target, symbol) in targets {
            menu.addItem(VideoMenuAction.item("Tell the Agent About \(target.title(edit: edit))", symbol: symbol) { [weak studio] in
                studio?.player.pause()
                studio?.tell(target)
            })
        }
        return menu
    }
}

/// Play, the time, and what the clip under the playhead is and why it is
/// there (the agent's own note).
private struct VideoTransport: View {
    @ObservedObject var studio: VideoStudio
    let point: (String) -> Void
    @Environment(\.textScale) private var textScale
    @State private var width: CGFloat = 0

    /// In a small window the slider goes first: pinching the timeline zooms too.
    private var isNarrow: Bool { width > 0 && width < 600 * textScale }

    var body: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            HStack(spacing: 2) {
                control("backward.end.fill", "Previous cut (↑)") { studio.step(cut: -1) }
                control(studio.isPlaying ? "pause.fill" : "play.fill", studio.isPlaying ? "Pause (Space in the timeline)" : "Play (Space in the timeline)", size: 16) { studio.togglePlay() }
                control("forward.end.fill", "Next cut (↓)") { studio.step(cut: 1) }
            }
            VideoTimeLabel(studio: studio)
            clipLine
                .frame(maxWidth: .infinity, alignment: .leading)
            if studio.view == .video, let edit = studio.edit, edit.hasScenes, !edit.sceneSpans.isEmpty {
                VideoSceneMenu(studio: studio, scenes: edit.sceneSpans, compact: isNarrow)
            }
            Button {
                studio.player.pause()
                if let pointer = studio.pointer { point(pointer) }
            } label: {
                // Narrow, with a scene menu beside it: the icon alone, or the row is wider than the stage.
                Label("Tell the Agent", systemImage: "text.bubble")
                    .labelStyle(isNarrow && studio.edit?.hasScenes == true ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
                    .scaledFont(.callout)
            }
            .fixedSize()
            .disabled(studio.reel.pieces.isEmpty)
            .help("Types this moment into the agent's prompt, so you can say what to change here")
            if !isNarrow {
                Slider(value: Binding(get: { log2(studio.zoom) }, set: { studio.zoom = pow(2, $0) }), in: 0...log2(VideoStudio.maxZoom)) {
                    Text("Zoom")
                } minimumValueLabel: {
                    Image(systemName: "minus.magnifyingglass")
                } maximumValueLabel: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 120)
                .help("Zoom the timeline (or pinch on it)")
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    @ViewBuilder private var clipLine: some View {
        if let piece = studio.current {
            VStack(alignment: .leading, spacing: 1) {
                Text(piece.kept ? (piece.note ?? "Clip \(piece.clip ?? 0)") : "Cut out of the video")
                    .scaledFont(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(detail(piece))
                    .scaledFont(.caption.monospacedDigit())
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
            }
            .help(piece.note ?? "")
        }
    }

    private func detail(_ piece: VideoReel.Piece) -> String {
        let file = studio.edit?.sources[piece.src].map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? piece.src
        let range = "\(VideoClock.text(piece.start))–\(VideoClock.text(piece.end)) of \(file)"
        guard let clip = piece.clip else { return range }
        if let edit = studio.edit, edit.hasScenes, let (span, n) = edit.scene(ofClip: clip - 1) {
            return "Clip \(n) of \(span.clips.count) in \(span.name) · \(range)"
        }
        return "Clip \(clip) of \(studio.edit?.clips.count ?? 0) · \(range)"
    }

    private func control(_ icon: String, _ help: String, size: CGFloat = 12, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .scaledFont(.system(size: size))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(studio.reel.pieces.isEmpty)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Which scene is shown: the whole video, or one scene alone (the player
/// plays only it, the timeline shows only it, Versions are its own). The
/// timeline's scenes row does the same: a double-click, or its menu.
private struct VideoSceneMenu: View {
    @ObservedObject var studio: VideoStudio
    let scenes: [VideoSceneSpan]
    /// A narrow stage: the icon and the shown scene's number only.
    let compact: Bool

    var body: some View {
        Menu {
            Toggle("Whole Video", isOn: Binding(get: { studio.focus == nil }, set: { _ in studio.setFocus(nil) }))
            Divider()
            ForEach(scenes) { scene in
                Toggle(isOn: Binding(get: { studio.focus == scene.name }, set: { _ in studio.setFocus(scene.name) })) {
                    Text("\(scene.number). \(scene.name)")
                    Text((scene.end > scene.start ? "\(VideoClock.text(scene.start))–\(VideoClock.text(scene.end))" : "Empty")
                         + (scene.note.map { $0.isEmpty ? "" : " · \($0)" } ?? ""))
                }
                // Nothing to play or show yet.
                .disabled(scene.end <= scene.start)
            }
        } label: {
            let shown = studio.focus.flatMap { name in scenes.first { $0.name == name } }
            Label(compact ? shown.map { "\($0.number)" } ?? "" : studio.focus ?? "Whole Video",
                  systemImage: studio.focus == nil ? "film" : "rectangle.center.inset.filled")
                .labelStyle(compact && shown == nil ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
                .scaledFont(.callout)
                .lineLimit(1)
        }
        .menuStyle(.button)
        .fixedSize()
        .accessibilityLabel(studio.focus.map { "Scene \($0)" } ?? "Whole Video")
        .help(studio.focus.map { "Only the scene “\($0)” is shown: the player plays it, the timeline shows it, Versions are its own. Pick Whole Video to see all of it." }
              ?? "Show one scene alone: play it, see it on the timeline and go back through its own versions")
    }
}

/// The running time, an AppKit label moved by the player's own clock.
private struct VideoTimeLabel: NSViewRepresentable {
    @ObservedObject var studio: VideoStudio
    @Environment(\.textScale) private var textScale

    final class Label: NSTextField {
        weak var studio: VideoStudio?
        func tick() {
            guard let studio else { return }
            let text = "\(VideoClock.text(studio.time)) / \(VideoClock.text(studio.duration, tenths: false))"
            if text != stringValue { stringValue = text }
        }
    }

    func makeNSView(context: Context) -> Label {
        let label = Label(labelWithString: "")
        label.studio = studio
        studio.onTime[ObjectIdentifier(label)] = { [weak label] _ in label?.tick() }
        return label
    }

    func updateNSView(_ label: Label, context: Context) {
        label.font = .monospacedDigitSystemFont(ofSize: 12 * textScale, weight: .regular)
        label.tick()
    }

    /// A fixed size: the text changes ten times a second and must not ask for layout.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Label, context: Context) -> CGSize? {
        CGSize(width: 98 * textScale, height: 16 * textScale)
    }

    static func dismantleNSView(_ label: Label, coordinator: ()) { label.studio?.onTime[ObjectIdentifier(label)] = nil }
}

/// Over the picture while an earlier version is shown.
private struct VideoVersionBanner: View {
    @ObservedObject var studio: VideoStudio

    var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "clock.arrow.circlepath")
            Text("Earlier version\(studio.focus.map { " of “\($0)”" } ?? ""): \(studio.shownVersion?.title ?? "")")
                .lineLimit(1)
                .truncationMode(.tail)
            Button("Use This Version") { studio.restoreShownVersion() }
            Button("Back to Now") { studio.show(nil) }
        }
        .scaledFont(.callout)
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .glassCapsule()
    }
}

/// A label style picked at run time (`.labelStyle` takes one concrete type).
private struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ style: S) { make = { AnyView(Label($0).labelStyle(style)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
