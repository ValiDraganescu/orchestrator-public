import AppKit
import OrchestratorCore
import OrchestratorVideo
import OrchestratorUI
import SwiftUI

/// The timeline: ruler, pictures, sound, words, blurs and the layers over
/// the picture (text, pictures, other videos, music), packed into lanes. One
/// AppKit view that draws only what is in sight; the playhead is a layer the
/// player moves directly. It shows the edit, it never changes it: a click
/// goes to that moment, nothing can be dragged or trimmed. A right-click on
/// a clip, words, a blur, a transition or a layer tells the agent about it
/// (`VideoReference`); hovering says what it is.
struct VideoTimeline: NSViewRepresentable {
    @ObservedObject var studio: VideoStudio
    @Environment(\.textScale) private var textScale

    func makeNSView(context: Context) -> VideoTimelineNSView { VideoTimelineNSView(studio: studio) }

    func updateNSView(_ view: VideoTimelineNSView, context: Context) {
        view.show(reel: studio.reel, index: studio.index, edit: studio.edit, scene: studio.scene, focus: studio.focusSpan,
                  zoom: studio.zoom, textScale: textScale)
    }

    static func dismantleNSView(_ view: VideoTimelineNSView, coordinator: ()) { view.detach() }
}

final class VideoTimelineNSView: NSView, NSViewToolTipOwner {
    private weak var studio: VideoStudio?
    private var reel = VideoReel.empty
    private var index: [String: VideoSourceIndex] = [:]
    private var edit: VideoEdit?
    /// The layers as bars, one per layer, each on a lane.
    private var bars: [Bar] = []
    private var lanes = 0
    private var duration = 0.0
    /// The scenes (a video with scenes, the video view), and the one shown alone:
    /// the timeline is then only its time.
    private var scenes: [VideoSceneSpan] = []
    private var focus: VideoSceneSpan?
    private var zoom = 1.0
    private var textScale: CGFloat = 1
    /// The reel time at the left edge.
    private var left = 0.0
    private let playhead = CALayer()
    /// Where hover tips are, gathered while drawing.
    private var tips: [NSRect] = []
    private let knob = CALayer()

    // Row geometry. The gutter holds the row names.
    private var gutter: CGFloat { 62 * textScale }
    private let trailing: CGFloat = 12
    private let ruler: CGFloat = 22
    private let laneHeight: CGFloat = 17
    private var layerRows: CGFloat { lanes == 0 ? 0 : CGFloat(lanes) * laneHeight + 8 }
    /// The scenes' row under the ruler, when the video has scenes (`VideoStage` grows by it).
    static let sceneRowHeight: CGFloat = 22
    private var sceneRows: CGFloat { scenes.isEmpty ? 0 : Self.sceneRowHeight }
    private var sceneRow: NSRect { NSRect(x: 0, y: ruler, width: bounds.width, height: max(0, sceneRows - 4)) }
    private var picture: NSRect {
        NSRect(x: 0, y: ruler + sceneRows, width: bounds.width, height: max(30, bounds.height - ruler - sceneRows - 102 - layerRows))
    }
    private var sound: NSRect { NSRect(x: 0, y: picture.maxY + 6, width: bounds.width, height: 40) }
    private var words: NSRect { NSRect(x: 0, y: sound.maxY + 6, width: bounds.width, height: 20) }
    private var blurs: NSRect { NSRect(x: 0, y: words.maxY + 6, width: bounds.width, height: 14) }
    /// The lanes in sight: all of them when the timeline is tall enough, else as many as fit, the rest
    /// scrolled to (`laneScroll`, a vertical scroll over the row) when the stage gives the player room first.
    private var layersRow: NSRect {
        NSRect(x: 0, y: blurs.maxY + 8, width: bounds.width, height: max(0, min(layerRows - 8, bounds.height - blurs.maxY - 8)))
    }
    private var laneScroll: CGFloat = 0
    private var maxLaneScroll: CGFloat { max(0, CGFloat(lanes) * laneHeight - 3 - layersRow.height) }

    struct Bar: Equatable {
        let index: Int
        let kind: String
        let follow: Bool
        let label: String
        let from: Double
        let to: Double
        var lane = 0
    }

    init(studio: VideoStudio) {
        self.studio = studio
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        playhead.backgroundColor = NSColor.systemRed.cgColor
        knob.backgroundColor = NSColor.systemRed.cgColor
        knob.cornerRadius = 4.5
        layer?.addSublayer(playhead)
        layer?.addSublayer(knob)
        studio.onTime[ObjectIdentifier(self)] = { [weak self] in self?.timeChanged($0) }
        studio.thumbnails.onChange = { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { nil }

    func detach() {
        studio?.onTime[ObjectIdentifier(self)] = nil
        studio?.thumbnails.onChange = {}
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(reel: VideoReel, index: [String: VideoSourceIndex], edit: VideoEdit?, scene: VideoScene?, focus: VideoSceneSpan?,
              zoom: Double, textScale: CGFloat) {
        let bars = Self.bars(scene, edit)
        let scenes = scene == nil ? [] : edit?.sceneSpans ?? []
        let changed = reel != self.reel || index != self.index || edit != self.edit || textScale != self.textScale || bars != self.bars
            || scenes != self.scenes || focus != self.focus
        guard changed || zoom != self.zoom else { return }
        // Another scene alone, or the whole video again: from its start.
        if focus?.name != self.focus?.name { left = focus?.start ?? 0 }
        (self.scenes, self.focus) = (scenes, focus)
        if zoom != self.zoom, bounds.width > 0 {
            // Zoom around the playhead when it is in sight, else the middle.
            let now = studio?.time ?? 0, x = self.x(now)
            let anchor = x >= gutter && x <= bounds.width ? x : (gutter + bounds.width) / 2
            let held = time(at: anchor)
            (self.reel, self.zoom, self.textScale) = (reel, zoom, textScale)
            left = held - Double(anchor - gutter) / scale
        }
        (self.reel, self.index, self.edit, self.zoom, self.textScale) = (reel, index, edit, zoom, textScale)
        self.bars = bars
        lanes = (bars.map(\.lane).max() ?? -1) + 1
        laneScroll = min(laneScroll, maxLaneScroll)
        duration = max(reel.duration, scene?.duration ?? 0)
        clampLeft()
        needsDisplay = true
        placePlayhead()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        laneScroll = min(laneScroll, maxLaneScroll)
        clampLeft()
        needsDisplay = true
        placePlayhead()
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // MARK: Time and place

    /// The time the timeline shows at zoom 1: the scene shown alone, or the whole video.
    private var windowStart: Double { focus?.start ?? 0 }
    private var windowLength: Double { focus.map { $0.until - $0.start } ?? duration }

    /// Points per second.
    private var scale: Double { max(0.01, Double(bounds.width - gutter - trailing)) / max(0.1, windowLength) * zoom }
    private func x(_ t: Double) -> CGFloat { gutter + CGFloat((t - left) * scale) }
    private func time(at x: CGFloat) -> Double { left + Double(x - gutter) / scale }
    private var span: Double { Double(max(1, bounds.width - gutter - trailing)) / scale }
    private func clampLeft() { left = min(max(windowStart, left), max(windowStart, windowStart + windowLength - span)) }

    private func timeChanged(_ t: Double) {
        if studio?.isPlaying == true, t < left || t > left + span * 0.97 {
            left = t - span * 0.05
            clampLeft()
            needsDisplay = true
        }
        placePlayhead()
    }

    private func placePlayhead() {
        let x = x(studio?.time ?? 0), hidden = reel.pieces.isEmpty || x < gutter - 1 || x > bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playhead.isHidden = hidden
        knob.isHidden = hidden
        playhead.frame = CGRect(x: x - 0.75, y: ruler - 8, width: 1.5, height: max(0, max(blurs.maxY, layersRow.maxY) - ruler + 8))
        knob.frame = CGRect(x: x - 4.5, y: ruler - 12, width: 9, height: 9)
        CATransaction.commit()
        setAccessibilityValue(VideoClock.text(studio?.time ?? 0))
    }

    // MARK: Input: look and listen, never edit

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // A double-click on a scene shows it alone, and on it again the whole video.
        if event.clickCount == 2, let studio, case .scene(let name)? = reference(at: convert(event.locationInWindow, from: nil)) {
            studio.setFocus(studio.focus == name ? nil : name)
            return
        }
        scrub(event)
    }

    override func mouseDragged(with event: NSEvent) { scrub(event) }

    private func scrub(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        guard x >= gutter - 4 else { return }
        studio?.seek(time(at: x))
    }

    override func scrollWheel(with event: NSEvent) {
        // Up and down over the layers, when some lanes are out of sight, scrolls them; anything else pans in time.
        let point = convert(event.locationInWindow, from: nil)
        if maxLaneScroll > 0, layersRow.contains(point), abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            laneScroll = min(max(0, laneScroll - event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 12)), maxLaneScroll)
            needsDisplay = true
            return
        }
        let delta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        left -= Double(delta) * (event.hasPreciseScrollingDeltas ? 1 : 12) / scale
        clampLeft()
        needsDisplay = true
        placePlayhead()
    }

    override func magnify(with event: NSEvent) {
        guard let studio else { return }
        studio.zoom = min(max(1, studio.zoom * (1 + event.magnification)), VideoStudio.maxZoom)
    }

    override func keyDown(with event: NSEvent) {
        guard let studio else { return }
        switch event.keyCode {
        case 49: studio.togglePlay()
        case 123: studio.seek(studio.time - (event.modifierFlags.contains(.shift) ? 5 : 1))
        case 124: studio.seek(studio.time + (event.modifierFlags.contains(.shift) ? 5 : 1))
        case 126: studio.step(cut: -1)
        case 125: studio.step(cut: 1)
        default: super.keyDown(with: event)
        }
    }

    // MARK: Pointing the agent at things

    /// What is drawn at `point`: a layer, a transition, a clip, words or a blur.
    func reference(at point: NSPoint) -> VideoReference? {
        guard point.x >= gutter else { return nil }
        let t = time(at: point.x)
        if !scenes.isEmpty, sceneRow.contains(point) {
            return scenes.last { $0.start <= t && t < $0.until }.map { .scene($0.name) }
        }
        if lanes > 0, layersRow.contains(point) {
            let lane = Int((point.y - layersRow.minY + laneScroll) / laneHeight)
            // The later bar is drawn over the earlier.
            return bars.last { $0.lane == lane && $0.from <= t && t <= $0.to }.map { .layer($0.index) }
        }
        let here = reel.pieces.filter { $0.at <= t && t < $0.at + $0.length }
        if picture.contains(point) {
            if let incoming = here.last, incoming.overlap > 0, t < incoming.at + incoming.overlap { return .transition(incoming) }
            return here.last.map { .clip($0) }
        }
        if words.contains(point) {
            for piece in here.reversed() {
                if let group = wordGroups(piece).first(where: { piece.reelTime($0.start) - 0.05 <= t && t <= piece.reelTime($0.end) + 0.05 }) {
                    return .words(piece, start: group.start, end: group.end, text: group.text)
                }
            }
            return nil
        }
        if blurs.contains(point), let piece = here.last {
            let moment = piece.sourceTime(t)
            return edit?.blurs.indices.last { i in
                let b = edit!.blurs[i]
                return b.src == piece.src && b.start <= moment && moment <= b.end
            }.map { .blur($0) }
        }
        return nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let studio, let edit, let target = reference(at: convert(event.locationInWindow, from: nil)) else { return nil }
        let menu = NSMenu()
        menu.addItem(VideoMenuAction.item("Tell the Agent About \(target.title(edit: edit))", symbol: "text.bubble") { [weak studio] in
            studio?.player.pause()
            studio?.tell(target)
        })
        if case .scene(let name) = target {
            let alone = studio.focus == name
            menu.addItem(VideoMenuAction.item(alone ? "Show the Whole Video" : "Show Only This Scene", symbol: alone ? "film" : "rectangle.center.inset.filled") { [weak studio] in
                studio?.setFocus(alone ? nil : name)
            })
        }
        return menu
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let edit, let target = reference(at: point) else { return "" }
        let text = target.text(edit: edit, scene: studio?.scene, version: nil).trimmingCharacters(in: .whitespaces)
        return String(text.dropFirst().dropLast()) + "\nRight-click to tell the agent about it."
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Timeline" }
    override func accessibilityPerformIncrement() -> Bool { studio?.step(cut: 1); return true }
    override func accessibilityPerformDecrement() -> Bool { studio?.step(cut: -1); return true }

    // MARK: Drawing

    /// One colour per source, so the join between recordings is plain.
    private static let sourceColors: [NSColor] = [.systemBlue, .systemPurple, .systemTeal, .systemPink, .systemIndigo, .systemBrown]

    private func color(of src: String) -> NSColor {
        let order = (edit?.sources.keys.sorted() ?? []).firstIndex(of: src) ?? 0
        return Self.sourceColors[order % Self.sourceColors.count]
    }

    private func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size * textScale, weight: weight)
    }

    private func label(_ text: String, _ rect: NSRect, size: CGFloat = 10, weight: NSFont.Weight = .regular, color: NSColor, center: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = center ? .center : .left
        let string = NSAttributedString(string: text, attributes: [.font: font(size, weight), .foregroundColor: color, .paragraphStyle: style])
        let height = string.size().height
        string.draw(with: NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let secondary = NSColor(AppShellTokens.secondaryInk), tertiary = NSColor(AppShellTokens.tertiaryInk)
        for (name, row) in [("Picture", picture), ("Sound", sound), ("Words", words), ("Hidden", blurs)] {
            label(name, NSRect(x: 12, y: row.minY, width: gutter - 16, height: row.height), color: secondary)
        }
        if lanes > 0 { label("Layers", NSRect(x: 12, y: layersRow.minY, width: gutter - 16, height: laneHeight), color: secondary) }
        if !scenes.isEmpty { label("Scenes", NSRect(x: 12, y: sceneRow.minY, width: gutter - 16, height: sceneRow.height), color: secondary) }
        tips = []
        removeAllToolTips()
        guard !reel.pieces.isEmpty else { return }
        context.saveGState()
        context.clip(to: NSRect(x: gutter, y: 0, width: bounds.width - gutter, height: bounds.height))
        drawRuler(tertiary)
        drawScenes()
        let end = left + span + 1
        for piece in reel.pieces where piece.at < end && piece.at + piece.length > left {
            drawPicture(piece, context)
            drawSound(piece, context, tertiary)
            drawWords(piece, secondary)
            drawBlurs(piece)
            drawTransition(piece)
        }
        context.saveGState()
        context.clip(to: layersRow)
        for bar in bars where bar.from < end && bar.to > left { drawBar(bar) }
        context.restoreGState()
        drawLaneScroller()
        context.restoreGState()
        // Hover says what a thing is: one tip area per thing drawn.
        let clipped = NSRect(x: gutter, y: 0, width: bounds.width - gutter, height: bounds.height)
        for piece in reel.pieces where piece.at < end && piece.at + piece.length > left {
            tips.append(frame(piece, in: picture))
            tips.append(frame(piece, in: words))
            tips.append(frame(piece, in: blurs))
        }
        for rect in tips where !rect.intersection(clipped).isEmpty { addToolTip(rect.intersection(clipped), owner: self, userData: nil) }
    }

    private func drawRuler(_ ink: NSColor) {
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = steps.first { $0 * scale >= 64 * Double(textScale) } ?? 1200
        var t = (left / step).rounded(.down) * step
        while t <= min(left + span, duration) {
            let at = x(t)
            ink.withAlphaComponent(0.5).setFill()
            NSRect(x: at, y: ruler - 5, width: 1, height: 4).fill()
            label(VideoClock.text(t, tenths: step < 1), NSRect(x: at + 4, y: 0, width: 60 * textScale, height: ruler - 2), size: 9.5, color: ink)
            t += step
        }
    }

    /// One band per scene, from its start to where the next comes in, its number and name on it.
    private func drawScenes() {
        for (i, scene) in scenes.enumerated() where scene.start < left + span && scene.until > left {
            let from = x(scene.start), to = x(scene.until)
            let band = NSRect(x: from, y: sceneRow.minY, width: max(2, to - from - 1.5), height: sceneRow.height)
            let shown = focus?.name == scene.name
            (shown ? NSColor.controlAccentColor.withAlphaComponent(0.32) : NSColor.labelColor.withAlphaComponent(i % 2 == 0 ? 0.10 : 0.16)).setFill()
            NSBezierPath(roundedRect: band, xRadius: min(5, band.width / 2), yRadius: min(5, band.width / 2)).fill()
            let visible = band.intersection(NSRect(x: gutter, y: 0, width: bounds.width - gutter, height: bounds.height))
            if !visible.isNull, visible.width > 28 * textScale {
                label("\(scene.number)  \(scene.name)", visible.insetBy(dx: 7, dy: 0), size: 10, weight: .semibold, color: .labelColor)
            }
            tips.append(band)
        }
    }

    private func frame(_ piece: VideoReel.Piece, in row: NSRect) -> NSRect {
        let from = x(piece.at), to = x(piece.at + piece.length)
        // A hair of space between clips is the cut.
        return NSRect(x: from, y: row.minY, width: max(1, to - from - (to - from > 4 ? 1.5 : 0)), height: row.height)
    }

    private func drawPicture(_ piece: VideoReel.Piece, _ context: CGContext) {
        let box = frame(piece, in: picture), tint = color(of: piece.src)
        let path = NSBezierPath(roundedRect: box, xRadius: min(4, box.width / 3), yRadius: min(4, box.width / 3))
        context.saveGState()
        path.addClip()
        tint.withAlphaComponent(piece.kept ? 0.28 : 0.10).setFill()
        box.fill()
        if box.width > 3, let edit, let file = edit.sources[piece.src].map(edit.resolve), let studio {
            let size = edit.size, aspect = size.count == 2 && size[1] > 0 ? size[0] / size[1] : 16 / 9
            let width = max(20, (picture.height - 4) * aspect)
            var at = box.minX + max(0, ((gutter - box.minX) / width).rounded(.down)) * width
            // A clip narrower than its picture shows the middle of it.
            if box.width < width { at = box.midX - width / 2 }
            context.setAlpha(piece.kept ? 1 : 0.22)
            while at < min(box.maxX, bounds.width) {
                let moment = piece.sourceTime(min(piece.at + piece.length, time(at: max(at, box.minX) + (min(at + width, box.maxX) - max(at, box.minX)) / 2)))
                if let image = studio.thumbnails.image(path: file, at: moment) {
                    let target = NSRect(x: at, y: box.minY + 4, width: width, height: box.height - 4)
                    context.saveGState()
                    context.translateBy(x: 0, y: target.maxY + target.minY)
                    context.scaleBy(x: 1, y: -1)
                    context.draw(image, in: target)
                    context.restoreGState()
                }
                at += width
            }
            context.setAlpha(1)
        }
        if piece.kept {
            tint.setFill()
            NSRect(x: box.minX, y: box.minY, width: box.width, height: 4).fill()
        } else {
            hatch(box, context)
        }
        context.restoreGState()
        if piece.kept, piece.speed != 1 {
            badge(piece.speed.formatted(.number.precision(.fractionLength(0...1))) + "×", in: box)
        } else if !piece.kept, box.width > 44 * textScale {
            badge("cut", in: box)
        }
    }

    private func hatch(_ box: NSRect, _ context: CGContext) {
        NSColor.labelColor.withAlphaComponent(0.16).setStroke()
        let lines = NSBezierPath()
        lines.lineWidth = 1
        var at = max(box.minX, 0) - box.height
        at -= at.truncatingRemainder(dividingBy: 7)
        while at < min(box.maxX, bounds.width) {
            lines.move(to: NSPoint(x: at, y: box.maxY))
            lines.line(to: NSPoint(x: at + box.height, y: box.minY))
            at += 7
        }
        lines.stroke()
    }

    private func badge(_ text: String, in box: NSRect) {
        let width = NSAttributedString(string: text, attributes: [.font: font(9.5, .semibold)]).size().width + 8, height = 14 * textScale
        // Only the part of the clip in view. The timeline also draws a clip just
        // past either edge, which has none: a null rect, whose x is infinite, and
        // NSBezierPath throws on it (the Lab crashed on a zoomed timeline, 2026-12-18).
        let visible = box.intersection(NSRect(x: gutter, y: 0, width: bounds.width - gutter, height: bounds.height))
        guard !visible.isNull, visible.width >= width + 4 else { return }
        let at = NSRect(x: visible.minX + 3, y: box.maxY - height - 3, width: width, height: height)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: at, xRadius: height / 2, yRadius: height / 2).fill()
        label(text, at, size: 9.5, weight: .semibold, color: .white, center: true)
    }

    private func drawSound(_ piece: VideoReel.Piece, _ context: CGContext, _ ink: NSColor) {
        let box = frame(piece, in: sound)
        guard !piece.silent, let source = index[piece.src], source.step > 0, !source.levels.isEmpty else {
            ink.withAlphaComponent(0.35).setFill()
            NSRect(x: box.minX, y: box.midY, width: box.width, height: 1).fill()
            return
        }
        color(of: piece.src).withAlphaComponent(piece.kept ? 0.85 : 0.28).setFill()
        var at = max(box.minX, gutter)
        while at < min(box.maxX, bounds.width) {
            let a = Int(piece.sourceTime(time(at: at)) / source.step), b = Int(piece.sourceTime(time(at: at + 2)) / source.step)
            var top = 0
            if a < source.levels.count, a >= 0 { top = source.levels[a...min(max(a, b), source.levels.count - 1)].max() ?? 0 }
            let height = max(1, box.height * CGFloat(top) / 100)
            NSRect(x: at, y: box.midY - height / 2, width: 1.5, height: height).fill()
            at += 2
        }
    }

    /// The piece's words as drawn: word by word when there is room, else
    /// whole phrases (words less than 0.6 s apart).
    private func wordGroups(_ piece: VideoReel.Piece) -> [(start: Double, end: Double, text: String)] {
        guard !piece.silent, let all = index[piece.src]?.words else { return [] }
        let said = all.filter { ($0.start + $0.end) / 2 >= piece.start && ($0.start + $0.end) / 2 < piece.end }
        let single = scale >= 70 * Double(textScale)
        var groups: [(start: Double, end: Double, text: String)] = []
        for word in said {
            if !single, let last = groups.last, word.start - last.end < 0.6 {
                groups[groups.count - 1] = (last.start, word.end, last.text + " " + word.text)
            } else {
                groups.append((word.start, word.end, word.text))
            }
        }
        return groups
    }

    private func drawWords(_ piece: VideoReel.Piece, _ ink: NSColor) {
        let groups = wordGroups(piece)
        guard !groups.isEmpty else { return }
        let box = frame(piece, in: words)
        let single = scale >= 70 * Double(textScale)
        for group in groups {
            let from = max(box.minX, x(piece.reelTime(group.start))), to = min(box.maxX, x(piece.reelTime(group.end)))
            let pill = NSRect(x: from, y: box.minY, width: max(1.5, to - from), height: box.height)
            NSColor.labelColor.withAlphaComponent(piece.kept ? 0.09 : 0.04).setFill()
            NSBezierPath(roundedRect: pill, xRadius: min(4, pill.width / 2), yRadius: min(4, pill.width / 2)).fill()
            // A lone word fits or not; a phrase cut to two letters says nothing.
            if pill.width > (single ? 22 : 64) * textScale {
                label(group.text, pill.insetBy(dx: 4, dy: 0), size: 10, color: piece.kept ? .labelColor : ink.withAlphaComponent(0.6))
            }
        }
    }

    private func drawBlurs(_ piece: VideoReel.Piece) {
        for blur in edit?.blurs ?? [] where blur.src == piece.src && blur.start < piece.end && blur.end > piece.start {
            let from = x(piece.reelTime(max(blur.start, piece.start))), to = x(piece.reelTime(min(blur.end, piece.end)))
            let bar = NSRect(x: from, y: blurs.minY + 2, width: max(2, to - from - 1), height: blurs.height - 4)
            NSColor.systemOrange.withAlphaComponent(piece.kept ? 0.8 : 0.25).setFill()
            NSBezierPath(roundedRect: bar, xRadius: min(3, bar.width / 2), yRadius: min(3, bar.width / 2)).fill()
        }
    }

    // MARK: Layers

    /// One bar per layer (a layer that follows the main picture is in pieces;
    /// its bar spans them), packed into the fewest lanes, the first first.
    static let maxLanes = 12

    static func bars(_ scene: VideoScene?, _ edit: VideoEdit?) -> [Bar] {
        guard let scene, let layers = edit?.allLayers else { return [] }
        var spans: [Int: (from: Double, to: Double)] = [:]
        for item in scene.layers {
            let was = spans[item.index]
            spans[item.index] = (min(was?.from ?? item.origin, item.origin), max(was?.to ?? item.finish, item.finish))
        }
        var ends: [Double] = []
        var out: [Bar] = []
        for index in spans.keys.sorted() where layers.indices.contains(index) {
            let span = spans[index]!, layer = layers[index]
            var bar = Bar(index: index, kind: layer.kind, follow: layer.follow == true, label: layer.label, from: span.from, to: span.to)
            if let free = ends.firstIndex(where: { $0 <= bar.from + 0.001 }) {
                bar.lane = free; ends[free] = bar.to
            } else if ends.count >= maxLanes, let soonest = ends.indices.min(by: { ends[$0] < ends[$1] }) {
                // No more room: it shares the lane that frees first, over the bar there.
                bar.lane = soonest; ends[soonest] = max(ends[soonest], bar.to)
            } else {
                bar.lane = ends.count; ends.append(bar.to)
            }
            out.append(bar)
        }
        return out
    }

    private static var icons: [String: NSImage] = [:]

    /// The kind's symbol in the bar's colour, made once per kind.
    private static func icon(_ bar: Bar, tint: NSColor) -> NSImage? {
        let name = VideoReference.symbol(kind: bar.kind, follow: bar.follow)
        if let hit = icons[name] { return hit }
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold).applying(.init(paletteColors: [tint.blended(withFraction: 0.25, of: .black) ?? tint]))
        let made = NSImage(systemSymbolName: name, accessibilityDescription: bar.kind)?.withSymbolConfiguration(config)
        icons[name] = made
        return made
    }

    private static let kindColors: [String: NSColor] = [
        "text": .systemOrange, "image": .systemGreen, "video": .systemBlue, "audio": .systemPink, "color": .systemGray,
    ]

    private func drawBar(_ bar: Bar) {
        let from = x(bar.from), to = x(bar.to)
        let box = NSRect(x: from, y: layersRow.minY + CGFloat(bar.lane) * laneHeight - laneScroll, width: max(2, to - from - 1), height: laneHeight - 3)
        guard box.maxY > layersRow.minY, box.minY < layersRow.maxY else { return }
        let tint = Self.kindColors[bar.kind] ?? .systemGray
        tint.withAlphaComponent(0.30).setFill()
        let path = NSBezierPath(roundedRect: box, xRadius: min(4, box.width / 2), yRadius: min(4, box.width / 2))
        path.fill()
        tint.setFill()
        NSRect(x: box.minX, y: box.minY, width: min(3, box.width), height: box.height).fill()
        // The kind's symbol and the name stay in sight while the bar runs off the left edge.
        let visible = box.intersection(NSRect(x: gutter, y: 0, width: bounds.width - gutter, height: bounds.height))
        var text = visible.insetBy(dx: 6, dy: 0)
        if visible.width > 18, let icon = Self.icon(bar, tint: tint) {
            let side = box.height - 4
            icon.draw(in: NSRect(x: text.minX, y: box.minY + 2, width: side, height: side))
            text = NSRect(x: text.minX + side + 4, y: text.minY, width: text.width - side - 4, height: text.height)
        }
        if text.width > 24 * textScale {
            label(bar.label, text, size: 9.5, weight: .medium, color: .labelColor)
        }
        tips.append(box.intersection(layersRow))
    }

    /// A thin bar at the right edge of the layers when some lanes are out of sight: how many, and where you are.
    private func drawLaneScroller() {
        let total = CGFloat(lanes) * laneHeight - 3
        guard maxLaneScroll > 0, total > 0 else { return }
        let track = NSRect(x: bounds.width - 5, y: layersRow.minY, width: 3, height: layersRow.height)
        let thumb = NSRect(x: track.minX, y: track.minY + track.height * laneScroll / total, width: 3, height: max(12, track.height * layersRow.height / total))
        NSColor.secondaryLabelColor.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
        NSColor.secondaryLabelColor.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: 1.5, yRadius: 1.5).fill()
    }

    /// Where a clip comes in over the one before: the overlap, marked on the picture.
    private func drawTransition(_ piece: VideoReel.Piece) {
        guard piece.overlap > 0, let kind = piece.transition else { return }
        let from = x(piece.at), to = x(piece.at + piece.overlap)
        let band = NSRect(x: from, y: picture.minY, width: max(2, to - from), height: picture.height)
        NSColor.white.withAlphaComponent(0.22).setFill()
        band.fill()
        NSColor.white.withAlphaComponent(0.8).setFill()
        NSRect(x: band.minX, y: band.minY, width: 1, height: band.height).fill()
        NSRect(x: band.maxX - 1, y: band.minY, width: 1, height: band.height).fill()
        let text = NSAttributedString(string: kind, attributes: [.font: font(9.5, .semibold)])
        if band.width >= text.size().width + 10 { badge(kind, in: band) }
    }
}
