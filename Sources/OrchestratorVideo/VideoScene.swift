import CoreGraphics
import Foundation

/// The edit resolved for drawing: every item with its place in the finished
/// video. Built from `edit.json` and a reel (the video, or the whole footage
/// without layers), then handed to the composer and the compositor.
public struct VideoScene: Sendable {
    public struct Item: Sendable {
        public enum Content: Sendable {
            /// A recording: `start` is the source time at the item's start.
            case video(src: String, start: Double, speed: Double)
            case image(path: String)
            case text(VideoTextSpec)
            case color(VideoColor)
            case sound
        }

        public var content: Content
        /// In the finished video.
        public var at: Double
        public var length: Double
        public var place: VideoPlace
        /// The composition track its frames or sound come from (set by the composer).
        public var videoTrack: Int32 = 0
        public var audioTrack: Int32 = 0
        /// A main clip coming in over the one before.
        public var transition: String?
        public var overlap: Double = 0
        public var scroll: Double?
        public var volume: Double = 1
        public var fade: (in: Double, out: Double) = (0.012, 0.012)
        /// The main clip number, or the layer's index in `layers`.
        public var index: Int
        public var isMain: Bool
        /// Where the sound comes from: a source key or a file.
        public var soundSource: String?

        /// The span its motion, keys and exit count from: a layer cut into
        /// pieces (`follow`) moves as one.
        public var origin: Double = 0
        public var finish: Double = 0

        public var end: Double { at + length }
        public func contains(_ t: Double) -> Bool { t >= at && t < end }
    }

    public var canvas: CGSize
    public var background: VideoColor
    public var duration: Double
    public var frameRate: Double
    public var mains: [Item] = []
    public var layers: [Item] = []
    public var blurs: [VideoEdit.Blur]
    /// What the edit asks for that this engine doesn't understand or can't find.
    public var warnings: [String] = []

    /// `withLayers` false: the main picture only, as it was recorded (the footage view).
    public static func make(edit: VideoEdit, reel: VideoReel, withLayers: Bool) -> VideoScene {
        let canvas = CGSize(width: edit.size.count == 2 ? edit.size[0] : 1920, height: edit.size.count == 2 ? edit.size[1] : 1080)
        var scene = VideoScene(canvas: canvas, background: VideoColor(edit.background) ?? .black, duration: reel.duration,
                               frameRate: edit.frameRate, blurs: edit.blurs)
        scene.warnings = edit.assemblyWarnings
        if edit.background != nil, VideoColor(edit.background) == nil { scene.warnings.append("background: \(edit.background!) is not a colour") }

        for piece in reel.pieces {
            let clip = withLayers ? piece.clip.flatMap { edit.clips.indices.contains($0 - 1) ? edit.clips[$0 - 1] : nil } : nil
            var item = Item(content: .video(src: piece.src, start: piece.start, speed: piece.speed), at: piece.at, length: piece.length,
                            place: clip?.place ?? VideoPlace(), index: piece.clip ?? 0, isMain: true)
            item.origin = piece.at; item.finish = piece.at + piece.length
            item.transition = withLayers ? piece.transition : nil
            item.overlap = withLayers ? piece.overlap : 0
            item.volume = piece.silent ? 0 : (clip?.volume ?? 1)
            item.soundSource = piece.silent ? nil : piece.src
            scene.mains.append(item)
            if let clip { scene.check(clip.place, edit.clipName(piece.clip ?? 0)) }
            if let t = piece.transition, withLayers, !VideoScene.transitions.contains(t) {
                scene.warnings.append("\(edit.clipName(piece.clip ?? 0)): transition \(t) is unknown; it fades")
            }
        }
        guard withLayers else { return scene }

        for (n, layer) in edit.allLayers.enumerated() {
            let name = "\(edit.layerName(n)) (\(layer.label))"
            guard let kind = layer.kindValue else { scene.warnings.append("\(name): kind \(layer.kind) is unknown; left out"); continue }
            // A scene's layer counts in its scene: from its start, its clips, its moments of the footage.
            let home = layer.scene.flatMap(edit.span(named:))
            let at: Double
            switch layer.at ?? .time(0) {
            case .time(let t): at = (home?.start ?? 0) + t
            case .clip(let number, let offset):
                let flat = home.map { $0.clips.lowerBound + number } ?? number
                guard home.map({ (1...max(1, $0.clips.count)).contains(number) && !$0.clips.isEmpty }) ?? true,
                      let piece = reel.pieces.first(where: { $0.clip == flat }) else {
                    scene.warnings.append("\(name): there is no clip \(number)\(home.map { " in scene “\($0.name)”" } ?? ""); left out"); continue
                }
                at = piece.at + offset
            case .source(let src, let t):
                let among = home.map { span in reel.pieces.filter { $0.clip.map { span.clips.contains($0 - 1) } ?? false } } ?? reel.pieces
                guard let time = VideoReel.time(of: t, in: src, among: among) else {
                    scene.warnings.append("\(name): \(src) at \(t) s is not in the \(home == nil ? "video" : "scene"); left out"); continue
                }
                at = time
            case .scene(let sceneName, let clip, let offset):
                guard let span = edit.span(named: sceneName) else {
                    scene.warnings.append("\(name): there is no scene “\(sceneName)”; left out"); continue
                }
                if let clip {
                    guard (1...max(1, span.clips.count)).contains(clip), !span.clips.isEmpty,
                          let piece = reel.pieces.first(where: { $0.clip == span.clips.lowerBound + clip }) else {
                        scene.warnings.append("\(name): scene “\(sceneName)” has no clip \(clip); left out"); continue
                    }
                    at = piece.at + offset
                } else {
                    at = span.start + offset
                }
            }
            let speed = max(0.05, layer.speed ?? 1)
            let start = layer.start ?? 0
            if kind == .video, layer.follow == true {
                // To the end of the main picture: of its scene, for a scene's.
                let finish = layer.dur.map { at + $0 } ?? home?.mainEnd ?? reel.duration
                var piecesMade = 0
                for piece in reel.pieces where piece.at < finish && piece.at + piece.length > at {
                    let from = max(at, piece.at), to = min(finish, piece.at + piece.length)
                    guard to - from > 0.001 else { continue }
                    var item = Item(content: .video(src: piece.src, start: piece.sourceTime(from), speed: piece.speed), at: from,
                                    length: to - from, place: layer.place, index: n, isMain: false)
                    item.origin = at; item.finish = finish; item.volume = 0
                    scene.layers.append(item)
                    piecesMade += 1
                }
                if piecesMade == 0 { scene.warnings.append("\(name): the main picture doesn't reach it; left out") }
                scene.check(layer.place, name)
                continue
            }
            var length = layer.dur ?? 4
            if kind == .video || kind == .audio, layer.dur == nil, let end = layer.end { length = max(0, end - start) / speed }
            guard length > 0 else { scene.warnings.append("\(name): it lasts no time; left out"); continue }

            let content: Item.Content
            switch kind {
            case .video:
                guard let src = layer.src, edit.sources[src] != nil else {
                    scene.warnings.append("\(name): video needs `src`, a key of sources"); continue
                }
                content = .video(src: src, start: start, speed: speed)
            case .audio:
                guard layer.src.map({ edit.sources[$0] != nil }) ?? false || layer.path != nil else {
                    scene.warnings.append("\(name): sound needs `src` (a key of sources) or `path`"); continue
                }
                content = .sound
            case .image:
                guard let path = layer.path.map(edit.resolve) else { scene.warnings.append("\(name): image needs `path`"); continue }
                if !FileManager.default.fileExists(atPath: path) { scene.warnings.append("\(name): no file at \(path)") }
                content = .image(path: path)
            case .text:
                guard let text = layer.text, !text.isEmpty else { scene.warnings.append("\(name): text needs `text`"); continue }
                content = .text(VideoTextSpec(text: text, sub: layer.sub, look: layer.look, style: layer.style, canvas: canvas))
                if let look = layer.look, !VideoTextSpec.looks.contains(look) { scene.warnings.append("\(name): look \(look) is unknown") }
            case .color:
                guard let color = VideoColor(layer.color) else { scene.warnings.append("\(name): color needs `color`, like #1F2937"); continue }
                content = .color(color)
            }
            var item = Item(content: content, at: at, length: length, place: layer.place, index: n, isMain: false)
            item.origin = at; item.finish = at + length
            item.scroll = layer.scroll ?? (layer.look == "ticker" ? 160 : nil)
            if kind == .text, layer.look == "ticker", layer.place.frame == nil {
                item.place.frame = [0, canvas.height * 0.92, canvas.width, canvas.height * 0.08]
            }
            switch kind {
            case .video:
                item.volume = layer.volume ?? 0
                item.soundSource = speed == 1 && item.volume > 0 ? layer.src : nil
            case .audio:
                item.volume = layer.volume ?? 1
                item.soundSource = layer.src ?? layer.path.map(edit.resolve)
            default:
                item.volume = 0
            }
            if let fade = layer.fade { item.fade = (fade.at(0) ?? 0.012, fade.at(1) ?? 0.012) }
            scene.check(layer.place, name)
            scene.layers.append(item)
        }
        scene.duration = max(scene.duration, (scene.layers.filter { if case .sound = $0.content { return false }; return true }.map(\.end).max() ?? 0))
        return scene
    }

    public static let transitions = Set(["fade", "dip", "zoom", "blur"])
        .union(["left", "right", "up", "down"].flatMap { ["slide-\($0)", "push-\($0)", "wipe-\($0)"] })
        .union(VideoKernels.names)
    public static let motions = Set(["fade", "pop", "zoom"])
        .union(["left", "right", "up", "down"].flatMap { ["slide-\($0)", "wipe-\($0)"] })
    public static let effects = Set<String>(["blur", "pixelate", "mono", "noir", "sepia", "vignette", "brightness", "contrast",
                                              "saturation", "sharpen", "bloom", "zoom", "chroma"])

    private mutating func check(_ place: VideoPlace, _ name: String) {
        if let f = place.frame, f.count != 4 { warnings.append("\(name): frame needs [x, y, width, height]") }
        if let f = place.crop, f.count != 4 { warnings.append("\(name): crop needs [x, y, width, height]") }
        if let fit = place.fit, !["fill", "fit", "stretch"].contains(fit) { warnings.append("\(name): fit \(fit) is unknown") }
        for e in place.effects ?? [] where !Self.effects.contains(e.type) { warnings.append("\(name): effect \(e.type) is unknown") }
        if let b = place.blend, VideoKernels.blends[b] == nil, b != "normal" { warnings.append("\(name): blend \(b) is unknown; drawn normally") }
        for m in [place.enter, place.exit].compactMap({ $0 }) where !Self.motions.contains(m.type) {
            warnings.append("\(name): motion \(m.type) is unknown")
        }
    }

    /// Items drawn at `t`, bottom to top.
    public func visible(at t: Double) -> [Item] {
        mains.filter { $0.contains(t) } + layers.filter { item in
            if case .sound = item.content { return false }
            return item.contains(t)
        }
    }
}

/// A colour from `#RGB`, `#RRGGBB`, `#RRGGBBAA` or a few names.
public struct VideoColor: Equatable, Sendable, Hashable {
    public var r, g, b, a: Double

    public static let black = VideoColor(r: 0, g: 0, b: 0, a: 1)
    public static let white = VideoColor(r: 1, g: 1, b: 1, a: 1)

    public init(r: Double, g: Double, b: Double, a: Double) { self.r = r; self.g = g; self.b = b; self.a = a }

    public init?(_ text: String?) {
        guard var s = text?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty else { return nil }
        let names = ["black": "000000", "white": "ffffff", "red": "e11d48", "green": "16a34a", "blue": "2563eb", "yellow": "facc15",
                     "orange": "f97316", "gray": "6b7280", "grey": "6b7280", "clear": "00000000", "transparent": "00000000"]
        if let hex = names[s] { s = hex }
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let full = s.count == 6 ? (v << 8 | 0xFF) : v
        r = Double(full >> 24 & 0xFF) / 255; g = Double(full >> 16 & 0xFF) / 255
        b = Double(full >> 8 & 0xFF) / 255; a = Double(full & 0xFF) / 255
    }

    public var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a].map { CGFloat($0) })!
    }
}
