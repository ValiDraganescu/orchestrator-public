import Foundation

/// `edit.json`: the whole edit of one video, written by the agent and drawn by
/// this module (the player, `orc video frame`, `orc video render`).
///
/// - `clips` are the main picture, one after another. Their times are seconds
///   of the source.
/// - `layers` lie on top of the main picture, the later over the earlier,
///   placed in seconds of the finished video.
/// - Boxes on the canvas (`frame`) are `[x, y, width, height]` in canvas pixels
///   from the top left (`size` is the canvas). Blur boxes and `crop` are in
///   pixels of the source.
///
/// Unknown keys are ignored, so an older app reads a newer file as far as it
/// understands it. `orc video check` says what it doesn't understand.
///
/// **Scenes.** An edit can be a list of `scenes`, each in its own file
/// (`scenes/<name>.json`: clips, blurs, layers counted from the scene's start).
/// `load` / `decode` put them one after another into one edit
/// (`VideoEditScenes.swift`), so everything else draws a video with scenes as
/// it draws any other; `sceneSpans` says where each scene is in it.
public struct VideoEdit: Decodable, Equatable, Sendable {
    public struct Clip: Decodable, Equatable, Sendable {
        public var src: String
        public var start: Double
        public var end: Double
        public var speed: Double?
        public var mute: Bool?
        public var note: String?
        /// The clip's own sound, 1 as recorded.
        public var volume: Double?
        /// How it comes in from the clip before: overlaps the two by `dur`.
        public var transition: VideoTransition?
        /// Where and how it is drawn; the whole canvas by default.
        public var place: VideoPlace
        /// Seconds of no main picture before it: a scene before it that ends
        /// with layers, not a clip. Not in the file; set when scenes are put
        /// together.
        public internal(set) var gap: Double = 0

        enum CodingKeys: String, CodingKey { case src, start = "in", end = "out", speed, mute, note, volume, transition }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            src = try c.decode(String.self, forKey: .src)
            start = try c.decode(Double.self, forKey: .start)
            end = try c.decode(Double.self, forKey: .end)
            speed = try c.decodeIfPresent(Double.self, forKey: .speed)
            mute = try c.decodeIfPresent(Bool.self, forKey: .mute)
            note = try c.decodeIfPresent(String.self, forKey: .note)
            volume = try c.decodeIfPresent(Double.self, forKey: .volume)
            transition = try c.decodeIfPresent(VideoTransition.self, forKey: .transition)
            place = try VideoPlace(from: decoder)
        }
    }

    public struct Blur: Decodable, Equatable, Sendable {
        public var src: String
        public var start: Double
        public var end: Double
        public var box: [Double]
        public var strength: Double?
        public var note: String?
        enum CodingKeys: String, CodingKey { case src, start = "in", end = "out", box, strength, note }
    }

    public var title: String?
    public var size: [Double]
    public var fps: Double?
    public var mic: Int?
    public var sources: [String: String]
    public var blur: [Blur]?
    public var clips: [Clip]
    /// The canvas where nothing is drawn. Black by default.
    public var background: String?
    /// Loudness of the final file in LUFS (`tools/render`).
    public var loudness: Double?
    public var layers: [VideoLayer]?
    /// The scenes' names in order, each `scenes/<name>.json` beside the file.
    public var scenes: [String]?
    /// The folder of `edit.json`: relative picture and sound paths start there.
    /// Not in the file; set by whoever reads it (`load(_:)`).
    public var folder: String?
    /// Where each scene is, once put together (empty without scenes). Not in the file.
    public internal(set) var sceneSpans: [VideoSceneSpan] = []
    /// The layers of the whole video (`layers` of `edit.json`), after every scene's.
    public internal(set) var topLayers: Range<Int> = 0..<0
    /// What putting the scenes together found wrong (a missing file, a clash of sources).
    public internal(set) var assemblyWarnings: [String] = []

    enum CodingKeys: String, CodingKey { case title, size, fps, mic, sources, blur, clips, background, loudness, layers, scenes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        size = try c.decode([Double].self, forKey: .size)
        fps = try c.decodeIfPresent(Double.self, forKey: .fps)
        mic = try c.decodeIfPresent(Int.self, forKey: .mic)
        sources = try c.decodeIfPresent([String: String].self, forKey: .sources) ?? [:]
        blur = try c.decodeIfPresent([Blur].self, forKey: .blur)
        // A video with scenes has its clips in the scenes' files.
        clips = try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []
        background = try c.decodeIfPresent(String.self, forKey: .background)
        loudness = try c.decodeIfPresent(Double.self, forKey: .loudness)
        layers = try c.decodeIfPresent([VideoLayer].self, forKey: .layers)
        scenes = try c.decodeIfPresent([String].self, forKey: .scenes)
        topLayers = 0..<(layers?.count ?? 0)
    }

    /// Reads an `edit.json`, and its scenes' files, and remembers its folder.
    public static func load(_ url: URL) throws -> VideoEdit {
        let folder = url.deletingLastPathComponent()
        return try decode(Data(contentsOf: url), folder: folder.path) { relative in
            let file = folder.appendingPathComponent(relative)
            return FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        }
    }

    /// An edit from its bytes. `scene` reads a scene's file by its path from
    /// the edit's folder (`scenes/intro.json`), nil when there is none: the
    /// files on disk, or those of an earlier version.
    public static func decode(_ data: Data, folder: String?, scene read: (String) throws -> Data?) throws -> VideoEdit {
        var edit = try JSONDecoder().decode(VideoEdit.self, from: data)
        edit.folder = folder
        if edit.scenes != nil { try edit.assembleScenes(read) }
        return edit
    }

    /// A path from the edit: `~` is the home folder, a relative one starts
    /// in the edit's folder.
    public func resolve(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        guard !expanded.hasPrefix("/"), let folder else { return expanded }
        return (folder as NSString).appendingPathComponent(expanded)
    }

    public var frameRate: Double { fps ?? 60 }
    public var blurs: [Blur] { blur ?? [] }
    public var allLayers: [VideoLayer] { layers ?? [] }
}

/// One thing on top of the main picture.
public struct VideoLayer: Decodable, Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable { case video, image, text, color, audio }

    /// `video`, `image`, `text`, `color` or `audio`.
    public var kind: String
    public var name: String?
    public var note: String?
    /// When it starts in the finished video.
    public var at: VideoAnchor?
    /// How long it stays. Video and sound default to their `in`…`out`; the
    /// rest to 4 s.
    public var dur: Double?
    /// Video and sound from `sources`, by key.
    public var src: String?
    /// A picture or sound by path (`~` is the home folder).
    public var path: String?
    public var start: Double?
    public var end: Double?
    public var speed: Double?
    /// Sound. Video layers are silent unless given one; sound layers play at 1.
    public var volume: Double?
    /// Seconds of fade in and out of the sound: `[in, out]`, or one for both.
    public var fade: VideoNumbers?
    /// Text: the line, and a smaller one under it.
    public var text: String?
    public var sub: String?
    /// Text: a ready look (`lower-third`, `title`, `caption`, `tag`, `ticker`),
    /// with `style` over it.
    public var look: String?
    public var style: VideoTextStyle?
    /// A colour layer's colour.
    public var color: String?
    /// Text moving left through its frame, in canvas pixels a second (a ticker).
    public var scroll: Double?
    /// A video layer showing the main picture's recording at the same moment,
    /// through every cut (another crop of it: the camera bubble of a screen
    /// recording, say). It needs no `src`; it lasts to the end unless `dur`.
    public var follow: Bool?
    public var place: VideoPlace
    /// The scene it is in, when the edit has scenes and it isn't one of the
    /// whole video's: its times count from that scene's start. Not in the file.
    public internal(set) var scene: String?

    public var kindValue: Kind? { Kind(rawValue: kind) }

    enum CodingKeys: String, CodingKey {
        case kind, name, note, at, dur, src, path, start = "in", end = "out", speed, volume, fade, text, sub, look, style, color, scroll, follow
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        at = try c.decodeIfPresent(VideoAnchor.self, forKey: .at)
        dur = try c.decodeIfPresent(Double.self, forKey: .dur)
        src = try c.decodeIfPresent(String.self, forKey: .src)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        start = try c.decodeIfPresent(Double.self, forKey: .start)
        end = try c.decodeIfPresent(Double.self, forKey: .end)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume)
        fade = try c.decodeIfPresent(VideoNumbers.self, forKey: .fade)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        sub = try c.decodeIfPresent(String.self, forKey: .sub)
        look = try c.decodeIfPresent(String.self, forKey: .look)
        style = try c.decodeIfPresent(VideoTextStyle.self, forKey: .style)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        scroll = try c.decodeIfPresent(Double.self, forKey: .scroll)
        follow = try c.decodeIfPresent(Bool.self, forKey: .follow)
        place = try VideoPlace(from: decoder)
    }

    /// What the timeline and messages call it.
    public var label: String {
        if let name, !name.isEmpty { return name }
        if let text, !text.isEmpty { return text }
        if let path { return (path as NSString).lastPathComponent }
        if let src { return "\(kind) \(src)" }
        if follow == true { return "\(kind) following the main picture" }
        return kind
    }
}

/// Where a clip or layer is drawn and how: the keys shared by both.
public struct VideoPlace: Decodable, Equatable, Sendable {
    /// `[x, y, width, height]` on the canvas, from the top left.
    public var frame: [Double]?
    /// How a picture fills its frame: `fill` (cropped to it), `fit` (all of it
    /// shows), `stretch`.
    public var fit: String?
    /// `[x, y, width, height]` of the source to use.
    public var crop: [Double]?
    public var opacity: Double?
    /// Rounded corners, in canvas pixels; `circle` rounds it fully.
    public var radius: Double?
    public var circle: Bool?
    public var border: Double?
    public var borderColor: String?
    /// A soft shadow under it, its size in canvas pixels.
    public var shadow: Double?
    public var effects: [VideoEffect]?
    /// How it mixes with what is under it: `multiply`, `screen`, `overlay`, `soft-light`, `hard-light`, `add`,
    /// `lighten`, `darken`, `difference`, `exclusion`, `color-dodge`, `color-burn`, `hue`, `saturation`,
    /// `color`, `luminosity` (`VideoKernels.blends`). Normal by default. `screen` lays light leaks, dust and
    /// sparks shot on black over the picture; `multiply` paper, grunge and shadows shot on white.
    public var blend: String?
    /// How it appears and goes.
    public var enter: VideoMotion?
    public var exit: VideoMotion?
    /// Moves over time; `t` is seconds from its start.
    public var keys: [VideoKey]?

    enum CodingKeys: String, CodingKey { case frame, fit, crop, opacity, radius, circle, border, borderColor, shadow, effects, blend, enter, exit, keys }

    public init() {}
}

public struct VideoTransition: Decodable, Equatable, Sendable {
    /// `fade`, `dip` (through the background), `slide-left|right|up|down`,
    /// `push-left|right|up|down`, `wipe-left|right|up|down`, `zoom`, `blur`, and the ones ported from
    /// gl-transitions (`VideoKernels.names`: `cross-zoom`, `dreamy`, `cube`, `glitch`, …).
    public var type: String
    public var dur: Double?
    public var duration: Double { max(0, dur ?? 0.5) }

    public init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) { type = name; dur = nil; return }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        dur = try c.decodeIfPresent(Double.self, forKey: .dur)
    }
    enum CodingKeys: String, CodingKey { case type, dur }
}

/// How a layer appears or goes: `fade`, `slide-left|right|up|down` (moving
/// that way), `wipe-left|right|up|down`, `pop`, `zoom`. A bare name or
/// `{"type": "fade", "dur": 0.4}`.
public struct VideoMotion: Decodable, Equatable, Sendable {
    public var type: String
    public var dur: Double?
    public var duration: Double { max(0.01, dur ?? 0.4) }

    public init(type: String, dur: Double?) { self.type = type; self.dur = dur }

    public init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) { type = name; dur = nil; return }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        dur = try c.decodeIfPresent(Double.self, forKey: .dur)
    }
    enum CodingKeys: String, CodingKey { case type, dur }
}

public struct VideoEffect: Decodable, Equatable, Sendable {
    /// `blur`, `pixelate`, `mono`, `noir`, `sepia`, `vignette`, `brightness`,
    /// `contrast`, `saturation`, `sharpen`, `bloom`, `zoom` (slow push in:
    /// `from` → `to`), `chroma` (keys out `color`, green by default).
    public var type: String
    public var amount: Double?
    public var from: Double?
    public var to: Double?
    public var color: String?
}

public struct VideoKey: Decodable, Equatable, Sendable {
    public var t: Double
    public var frame: [Double]?
    public var opacity: Double?
    public var scale: Double?
    /// Degrees, clockwise.
    public var rotate: Double?
    public var volume: Double?
}

public struct VideoTextStyle: Decodable, Equatable, Sendable {
    /// A font name (`Helvetica Neue`, `Avenir Next`); the system font by default.
    public var font: String?
    /// In canvas pixels.
    public var size: Double?
    /// `regular`, `medium`, `semibold`, `bold`, `heavy`, `black`.
    public var weight: String?
    public var italic: Bool?
    public var color: String?
    /// A box behind the text.
    public var background: String?
    /// `[horizontal, vertical]` inside the box, or one for both.
    public var padding: VideoNumbers?
    public var radius: Double?
    /// `left`, `center`, `right`.
    public var align: String?
    public var shadow: Double?
    public var uppercase: Bool?
    /// The width it wraps at, in canvas pixels.
    public var width: Double?
    public var subSize: Double?
    public var subColor: String?
    /// A bar of this colour down the box's left edge.
    public var accent: String?
}

/// One number or a list of them.
public struct VideoNumbers: Decodable, Equatable, Sendable {
    public var values: [Double]
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let one = try? c.decode(Double.self) { values = [one] } else { values = try c.decode([Double].self) }
    }
    public func at(_ i: Int) -> Double? { values.isEmpty ? nil : values[min(i, values.count - 1)] }
}

/// When a layer starts: seconds of the finished video, `{"clip": 12, "offset": 1.5}`
/// (from the start of main clip 12, counted from 1), or `{"src": "a", "t": 35.1}`
/// (that moment of a recording, wherever the edit puts it). The last two
/// follow the footage when cuts before it change. In a scene's file all three
/// count in that scene. `{"scene": "demo", "offset": 2}` (and with `"clip": 3`,
/// that scene's third clip) is for the whole video's layers: it stays with the
/// scene when the scenes before it change length.
public enum VideoAnchor: Decodable, Equatable, Sendable {
    case time(Double)
    case clip(Int, offset: Double)
    case source(String, t: Double)
    case scene(String, clip: Int?, offset: Double)

    enum CodingKeys: String, CodingKey { case clip, offset, src, t, scene }

    public init(from decoder: Decoder) throws {
        if let t = try? decoder.singleValueContainer().decode(Double.self) { self = .time(t); return }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let scene = try c.decodeIfPresent(String.self, forKey: .scene) {
            self = .scene(scene, clip: try c.decodeIfPresent(Int.self, forKey: .clip), offset: try c.decodeIfPresent(Double.self, forKey: .offset) ?? 0)
        } else if let clip = try c.decodeIfPresent(Int.self, forKey: .clip) {
            self = .clip(clip, offset: try c.decodeIfPresent(Double.self, forKey: .offset) ?? 0)
        } else {
            self = .source(try c.decode(String.self, forKey: .src), t: try c.decode(Double.self, forKey: .t))
        }
    }
}

/// What `tools/index` writes per source: sound levels and words.
public struct VideoSourceIndex: Codable, Equatable, Sendable {
    public var path: String
    public var duration: Double
    public var step: Double
    /// 0…100 per `step`, 100 the loudest.
    public var levels: [Int]
    public var words: [Word]

    public struct Word: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var text: String
        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            start = try c.decode(Double.self); end = try c.decode(Double.self); text = try c.decode(String.self)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(start); try c.encode(end); try c.encode(text)
        }
    }
}

/// What the player plays and the timeline draws: pieces of the sources one
/// after another. The video is the kept clips (a transition overlaps a clip
/// with the one before); the footage is every source from start to end, with
/// the parts the edit leaves out marked.
public struct VideoReel: Equatable, Sendable {
    public struct Piece: Equatable, Sendable, Identifiable {
        public let id: Int
        public let src: String
        /// In the source.
        public let start: Double
        public let end: Double
        public let speed: Double
        public let silent: Bool
        /// In the reel.
        public let at: Double
        public let length: Double
        /// Its number in `edit.json` (from 1), nil for a part that was cut.
        public let clip: Int?
        public let note: String?
        /// How it comes in over the piece before, and for how long they overlap.
        public let transition: String?
        public let overlap: Double
        public var kept: Bool { clip != nil }
        public func sourceTime(_ t: Double) -> Double { start + (t - at) * speed }
        public func reelTime(_ source: Double) -> Double { at + (source - start) / speed }
    }

    public private(set) var pieces: [Piece] = []
    public private(set) var duration: Double = 0

    public static let empty = VideoReel()

    /// The finished video's main picture. Lengths are whole frames.
    public static func video(_ edit: VideoEdit) -> VideoReel {
        var reel = VideoReel()
        let fps = edit.frameRate
        for (n, c) in edit.clips.enumerated() where c.end > c.start {
            let speed = c.speed ?? 1
            let length = Self.length(c, fps: fps)
            var at = reel.duration + c.gap, overlap = 0.0, kind: String?
            if c.gap <= 0, let t = c.transition, let before = reel.pieces.last {
                overlap = Self.overlap(t, before: before.length, length: length, fps: fps)
                if overlap > 0 { at = reel.duration - overlap; kind = t.type }
            }
            reel.add(src: c.src, start: c.start, end: c.end, speed: speed, silent: speed != 1 || c.mute == true,
                     at: at, length: length, clip: n + 1, note: c.note, transition: kind, overlap: overlap)
        }
        return reel
    }

    /// A clip's length in the video: whole frames.
    public static func length(_ c: VideoEdit.Clip, fps: Double) -> Double {
        max(1, ((c.end - c.start) / (c.speed ?? 1) * fps).rounded()) / fps
    }

    /// How long a transition overlaps a clip with the one before: whole
    /// frames, never more than nine tenths of either.
    public static func overlap(_ t: VideoTransition, before: Double, length: Double, fps: Double) -> Double {
        guard t.duration > 0 else { return 0 }
        return (min(t.duration, before * 0.9, length * 0.9) * fps).rounded(.down) / fps
    }

    /// The sources in full, in the order the video first uses them.
    public static func footage(_ edit: VideoEdit, durations: [String: Double]) -> VideoReel {
        var reel = VideoReel()
        var order: [String] = []
        for c in edit.clips where !order.contains(c.src) { order.append(c.src) }
        for src in order {
            var cursor = 0.0
            let clips = edit.clips.enumerated().filter { $0.element.src == src }.sorted { $0.element.start < $1.element.start }
            for (n, c) in clips where c.end > cursor {
                if c.start - cursor > 0.03 { reel.add(src: src, start: cursor, end: c.start, clip: nil, note: nil) }
                reel.add(src: src, start: max(cursor, c.start), end: c.end, clip: n + 1, note: c.note)
                cursor = c.end
            }
            if let total = durations[src], total - cursor > 0.03 { reel.add(src: src, start: cursor, end: total, clip: nil, note: nil) }
        }
        return reel
    }

    private mutating func add(src: String, start: Double, end: Double, speed: Double = 1, silent: Bool = false, at: Double? = nil,
                              length: Double? = nil, clip: Int?, note: String?, transition: String? = nil, overlap: Double = 0) {
        let piece = Piece(id: pieces.count, src: src, start: start, end: end, speed: speed, silent: silent, at: at ?? duration,
                          length: length ?? (end - start), clip: clip, note: note, transition: transition, overlap: overlap)
        pieces.append(piece)
        duration = max(duration, piece.at + piece.length)
    }

    /// The piece on screen at `t`; in a transition, the one going out.
    public func piece(at t: Double) -> Piece? {
        var low = 0, high = pieces.count
        while low < high {
            let mid = (low + high) / 2
            if pieces[mid].at + pieces[mid].length <= t { low = mid + 1 } else { high = mid }
        }
        return low < pieces.count ? pieces[low] : pieces.last
    }

    /// Where a moment of a source is in this reel: itself, or the next kept
    /// moment after it when it was cut.
    public func time(of source: Double, in src: String) -> Double? { Self.time(of: source, in: src, among: pieces) }

    /// The same among some of the pieces (a scene's).
    public static func time(of source: Double, in src: String, among pieces: [Piece]) -> Double? {
        let mine = pieces.filter { $0.src == src }
        if let hit = mine.first(where: { $0.start <= source && source < $0.end }) { return hit.reelTime(source) }
        return mine.filter { $0.start >= source }.min { $0.start < $1.start }?.at
    }
}

/// `1:05.2`, as the workspace's tools print times.
public enum VideoClock {
    public static func text(_ t: Double, tenths: Bool = true) -> String {
        let n = Int((max(0, t) * 10).rounded(.down))
        let base = String(format: "%d:%02d", n / 600, n / 10 % 60)
        return tenths ? base + ".\(n % 10)" : base
    }
}
