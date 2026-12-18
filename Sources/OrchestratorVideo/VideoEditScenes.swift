import Foundation

/// One scene's file, `scenes/<name>.json`: the same keys as a whole edit's
/// clips, blurs and layers, every time counted from the scene's start.
struct VideoSceneFile: Decodable {
    var note: String?
    var sources: [String: String]?
    var clips: [VideoEdit.Clip]?
    var blur: [VideoEdit.Blur]?
    var layers: [VideoLayer]?
}

/// Where a scene is in the video, once the scenes are put one after another.
public struct VideoSceneSpan: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let note: String?
    /// From the edit's folder: `scenes/<name>.json`.
    public let file: String
    /// Its number, from 1.
    public let number: Int
    /// In the video. A scene that comes in with a transition starts inside
    /// the scene before, by the transition's length.
    public internal(set) var start: Double
    public internal(set) var end: Double
    /// Where its last clip ends (its layers may go on after).
    public internal(set) var mainEnd: Double
    /// Its clips', layers' and blurs' indices in the put-together edit.
    public let clips: Range<Int>
    public let layers: Range<Int>
    public let blurs: Range<Int>
    /// Where the next scene starts (its transition in lies over this one's
    /// end), or this one's end: the scene's part of the video, which a render
    /// of the scene alone makes, so it shares its parts with the whole video's.
    public internal(set) var until: Double = 0
    public var length: Double { end - start }
    public func contains(_ t: Double) -> Bool { t >= start && t < end }
}

extension VideoEdit {
    /// Scene names are file names: letters, digits, `-` and `_`.
    public static func isSceneName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    public var hasScenes: Bool { scenes != nil }

    /// The scene named so.
    public func span(named name: String) -> VideoSceneSpan? { sceneSpans.first { $0.name == name } }

    /// The scene a clip of the put-together edit is in (its index), and its number there (from 1).
    public func scene(ofClip index: Int) -> (span: VideoSceneSpan, number: Int)? {
        sceneSpans.first { $0.clips.contains(index) }.map { ($0, index - $0.clips.lowerBound + 1) }
    }

    /// The scene a layer is in, nil for the whole video's, and its number there (from 1).
    public func scene(ofLayer index: Int) -> (span: VideoSceneSpan?, number: Int) {
        if let span = sceneSpans.first(where: { $0.layers.contains(index) }) { return (span, index - span.layers.lowerBound + 1) }
        return (nil, index - topLayers.lowerBound + 1)
    }

    /// The scene on screen at `t` (the later one in a transition between two).
    public func scene(at t: Double) -> VideoSceneSpan? {
        sceneSpans.last { $0.contains(t) } ?? (t >= (sceneSpans.last?.end ?? .infinity) ? sceneSpans.last : nil)
    }

    /// "clip 3", or "clip 2 of scene “demo”": as the agent finds it in the files.
    public func clipName(_ number: Int) -> String {
        guard hasScenes, let (span, n) = scene(ofClip: number - 1) else { return "clip \(number)" }
        return "clip \(n) of scene “\(span.name)”"
    }

    /// "blur 4", "blur 1 of scene “demo”", or "blur 2 of the whole video" (edit.json's come first).
    public func blurName(_ index: Int) -> String {
        guard hasScenes else { return "blur \(index + 1)" }
        if let span = sceneSpans.first(where: { $0.blurs.contains(index) }) { return "blur \(index - span.blurs.lowerBound + 1) of scene “\(span.name)”" }
        return "blur \(index + 1) of the whole video"
    }

    /// "layer 4", "layer 2 of scene “demo”", or "layer 1 of the whole video".
    public func layerName(_ index: Int) -> String {
        guard hasScenes else { return "layer \(index + 1)" }
        let (span, n) = scene(ofLayer: index)
        return span.map { "layer \(n) of scene “\($0.name)”" } ?? "layer \(n) of the whole video"
    }

    /// Puts the scenes one after another into this edit: their clips after
    /// each other, their layers with their scene (times count from its
    /// start), their blurs and sources with the whole video's. A scene lasts
    /// as long as its clips, or its pictures when they go on longer; the
    /// next one starts there, or inside it by its first clip's transition
    /// when this one ends with a clip. The whole video's own layers come
    /// last, drawn over every scene's.
    mutating func assembleScenes(_ read: (String) throws -> Data?) throws {
        let fps = frameRate
        var warnings: [String] = []
        if !clips.isEmpty { warnings.append("edit.json has clips and scenes: its \(clips.count) clips are left out (a scene's clips are in its file)") }
        var flatClips: [Clip] = []
        var flatBlurs = blur ?? []
        var flatLayers: [VideoLayer] = []
        var merged = sources
        var spans: [VideoSceneSpan] = []
        // The end of the video so far, of its main picture, and the last clip's length.
        var cursor = 0.0, mainEnd = 0.0
        var lastPiece: Double?
        var seen = Set<String>()
        for name in scenes ?? [] {
            guard Self.isSceneName(name) else { warnings.append("scene “\(name)”: a scene's name is a file name (letters, digits, - and _); left out"); continue }
            guard seen.insert(name).inserted else { warnings.append("scene “\(name)” is listed twice; the second is left out"); continue }
            let path = "scenes/\(name).json"
            var file = VideoSceneFile()
            if let data = try read(path) {
                do { file = try JSONDecoder().decode(VideoSceneFile.self, from: data) } catch {
                    // Half written, or wrong: the caller keeps what it had and says so.
                    throw SceneFailure(scene: name, underlying: error)
                }
            } else {
                warnings.append("scene “\(name)”: \(path) is missing; it is empty")
            }
            for (key, value) in file.sources ?? [:] {
                if let had = merged[key], had != value {
                    warnings.append("scene “\(name)”: source \(key) is \(had) in edit.json and \(value) here; edit.json's is used")
                } else {
                    merged[key] = value
                }
            }
            // The scene alone, for its length and its first clip's.
            var alone = self
            alone.scenes = nil
            alone.sources = merged
            alone.clips = file.clips ?? []
            alone.blur = (blur ?? []) + (file.blur ?? [])
            alone.layers = file.layers ?? []
            alone.topLayers = 0..<(file.layers?.count ?? 0)
            let reel = VideoReel.video(alone)
            let length = VideoScene.make(edit: alone, reel: reel, withLayers: true).duration

            var sceneClips = file.clips ?? []
            var start = cursor
            if let first = sceneClips.first, let firstPiece = reel.pieces.first {
                // In over the scene before only when that one ends with a clip.
                if let t = first.transition, let before = lastPiece, mainEnd >= cursor - 0.0005 {
                    let overlap = VideoReel.overlap(t, before: before, length: firstPiece.length, fps: fps)
                    start = cursor - overlap
                } else if first.transition != nil, !spans.isEmpty {
                    warnings.append("scene “\(name)”: the scene before ends with layers, not a clip; its first clip's transition has nothing to come in over, so it cuts")
                    sceneClips[0].transition = nil
                }
                sceneClips[0].gap = max(0, start - mainEnd)
                if sceneClips[0].gap > 0 { sceneClips[0].transition = nil }
            }
            let clipStart = flatClips.count, layerStart = flatLayers.count, blurStart = flatBlurs.count
            flatClips += sceneClips
            flatBlurs += file.blur ?? []
            flatLayers += (file.layers ?? []).map { layer in var l = layer; l.scene = name; return l }
            // An empty scene (just added) takes no time, and the next comes in over the one before it.
            let empty = sceneClips.isEmpty && (file.layers ?? []).isEmpty
            let end = empty ? start : start + max(length, 1 / fps)
            spans.append(VideoSceneSpan(name: name, note: file.note, file: path, number: spans.count + 1, start: start, end: end,
                                        mainEnd: start + reel.duration, clips: clipStart..<flatClips.count, layers: layerStart..<flatLayers.count,
                                        blurs: blurStart..<flatBlurs.count))
            if let last = reel.pieces.last { lastPiece = last.length; mainEnd = start + reel.duration }
            cursor = end
        }
        let top = layers ?? []
        topLayers = flatLayers.count..<(flatLayers.count + top.count)
        flatLayers += top
        clips = flatClips
        blur = flatBlurs.isEmpty ? nil : flatBlurs
        layers = flatLayers
        sources = merged
        // Where the next scene starts (the first of all after it: one comes in
        // over the one before, earlier than an empty scene between them); an
        // empty scene sits there, taking no time and making no cut.
        var later = Double.infinity
        for i in spans.indices.reversed() {
            spans[i].until = later.isFinite ? later : spans[i].end
            if spans[i].clips.isEmpty && spans[i].layers.isEmpty, later.isFinite {
                (spans[i].start, spans[i].end, spans[i].mainEnd) = (later, later, later)
            }
            later = min(later, spans[i].start)
        }
        sceneSpans = spans
        assemblyWarnings = warnings
    }

    /// A scene's file that can't be read as one.
    public struct SceneFailure: LocalizedError {
        public let scene: String
        public let underlying: Error
        public var errorDescription: String? { "scenes/\(scene).json can't be read: \(underlying.localizedDescription)" }
    }
}

/// `orc video map`: where every scene, clip and layer is in the finished
/// video, for the workspace's tools (they read the edit's files themselves,
/// and this for what only the engine works out: lengths, scene starts,
/// layers' times).
public enum VideoMap {
    public static func json(_ edit: VideoEdit) -> String {
        let reel = VideoReel.video(edit)
        let scene = VideoScene.make(edit: edit, reel: reel, withLayers: true)
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        let scenes: [[String: Any]] = edit.sceneSpans.map { s in
            ["name": s.name, "n": s.number, "file": s.file, "note": s.note ?? NSNull(), "start": r(s.start), "end": r(s.end), "until": r(s.until),
             "main_end": r(s.mainEnd), "clips": s.clips.count, "layers": s.layers.count]
        }
        let clips: [[String: Any]] = reel.pieces.map { p in
            let index = (p.clip ?? 1) - 1
            let home = edit.scene(ofClip: index)
            return ["n": p.clip ?? 0, "scene": home?.span.name ?? NSNull(), "sn": home?.number ?? (p.clip ?? 0), "src": p.src,
                    "in": p.start, "out": p.end, "speed": p.speed, "silent": p.silent, "at": r(p.at), "length": r(p.length),
                    "transition": p.transition ?? NSNull(), "overlap": r(p.overlap)]
        }
        var spans: [Int: (Double, Double)] = [:]
        for item in scene.layers {
            let was = spans[item.index]
            spans[item.index] = (min(was?.0 ?? item.origin, item.origin), max(was?.1 ?? item.finish, item.finish))
        }
        let layers: [[String: Any]] = edit.allLayers.indices.map { i in
            let (home, number) = edit.scene(ofLayer: i)
            var row: [String: Any] = ["n": i + 1, "scene": home?.name ?? NSNull(), "sn": number, "kind": edit.allLayers[i].kind,
                                      "label": edit.allLayers[i].label]
            if let (from, to) = spans[i] { row["from"] = r(from); row["to"] = r(to) } else { row["from"] = NSNull(); row["to"] = NSNull() }
            return row
        }
        let all: [String: Any] = ["duration": r(scene.duration), "fps": edit.frameRate, "scenes": scenes, "clips": clips,
                                  "layers": layers, "warnings": scene.warnings]
        let data = (try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
