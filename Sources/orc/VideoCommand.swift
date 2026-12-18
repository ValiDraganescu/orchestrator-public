import Foundation
import OrchestratorVideo

/// `orc video` — the Video tab's engine for the video agent's tools: checks an
/// `edit.json`, draws stills of the finished video and writes the final file,
/// exactly as the tab's player shows it (the same `OrchestratorVideo` code).
/// Needs no app and no socket, so it branches before main.swift's socket guard.
enum VideoCommand {
    static let usage = """
    usage: orc video check EDIT.json
           orc video map EDIT.json
           orc video frame EDIT.json --at T [--at T …] [--width PX] --out DIR
           orc video render EDIT.json OUT.mp4 [--width PX] [--scene NAME]
           orc video parts EDIT.json --cache DIR --sound OUT.m4a [--width PX] [--scene NAME] [--jobs N]
           orc video words AUDIO --out WORDS.json
    T is seconds of the finished video. Stills are DIR/frame-<T>.png.
    map: where every scene, clip and layer is in the finished video, as JSON (for the tools).
    render --scene: that scene only.
    parts: the picture in parts kept in DIR between renders (one per scene, long stretches cut at
    clips), only the parts that changed made again, N at once (3), and the sound in OUT.m4a; the
    last line is JSON: {"parts": [files in order], "sound": file or null, "length": s, …}.
    tools/render joins them with ffmpeg's concat.
    words: what is said in AUDIO with each word's times (Parakeet v2, on this Mac).
    """

    static func run(_ rest: [String]) -> Never {
        guard let sub = rest.first, rest.count >= 2 else { die(usage) }
        if sub == "words" { VideoWords.run(Array(rest.dropFirst())) }
        let editPath = (rest[1] as NSString).expandingTildeInPath
        let edit: VideoEdit
        do {
            edit = try VideoEdit.load(URL(fileURLWithPath: editPath))
        } catch let error as DecodingError {
            die("\(editPath) is not a valid edit: \(describe(error))")
        } catch {
            die("can't read \(editPath): \(error.localizedDescription)")
        }

        var times: [Double] = []
        var width: Double?
        var out: String?
        var sceneName: String?
        var cache: String?
        var sound: String?
        var jobs = 3
        var positional: [String] = []
        var i = 2
        while i < rest.count {
            let arg = rest[i]
            func value() -> String {
                i += 1
                guard i < rest.count else { die("\(arg) needs a value") }
                return rest[i]
            }
            switch arg {
            case "--at":
                for part in value().split(separator: ",") {
                    guard let t = Double(part.trimmingCharacters(in: .whitespaces)) else { die("--at takes seconds, like 12.5") }
                    times.append(t)
                }
            case "--width":
                guard let w = Double(value()), w >= 16 else { die("--width takes pixels") }
                width = w
            case "--out":
                out = (value() as NSString).expandingTildeInPath
            case "--scene":
                sceneName = value()
            case "--cache":
                cache = (value() as NSString).expandingTildeInPath
            case "--sound":
                sound = (value() as NSString).expandingTildeInPath
            case "--jobs":
                guard let n = Int(value()), n >= 1 else { die("--jobs takes a number") }
                jobs = n
            default:
                if arg.hasPrefix("--") { die("unknown option \(arg)\n\(usage)") }
                positional.append(arg)
            }
            i += 1
        }

        let at = times, wide = width, only = sceneName, workers = jobs
        if let only, edit.span(named: only) == nil {
            die("there is no scene “\(only)” (scenes: \(edit.sceneSpans.map(\.name).joined(separator: ", ")))")
        }
        if let only, let span = edit.span(named: only), span.until <= span.start, ["render", "parts", "frame"].contains(sub) {
            die("the scene “\(only)” is empty: give it clips or layers first")
        }
        switch sub {
        case "map":
            print(VideoMap.json(edit))
        case "check":
            let summary = VideoRender.summary(edit: edit)
            print(summary.lines.joined(separator: "\n"))
            for w in summary.warnings { print("warning: \(w)") }
            exit(summary.warnings.isEmpty ? 0 : 2)
        case "frame":
            guard !times.isEmpty, let out else { die(usage) }
            wait {
                try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                let stills = try await VideoRender.stills(edit: edit, at: at, width: wide ?? 960)
                for (t, image) in stills {
                    let url = URL(fileURLWithPath: out).appendingPathComponent(String(format: "frame-%.2f.png", t))
                    try VideoRender.writePNG(image, to: url)
                    print(url.path)
                }
            }
        case "render":
            guard let target = positional.first.map({ ($0 as NSString).expandingTildeInPath }) else { die(usage) }
            wait {
                let started = Date()
                let scene = try await VideoRender.export(edit: edit, to: URL(fileURLWithPath: target), width: wide, scene: only) { p in
                    try? FileHandle.standardError.write(contentsOf: Data("\(Int(p * 100))%\n".utf8))
                }
                for w in scene.warnings { print("warning: \(w)") }
                print(target)
                let length = only.flatMap(edit.span(named:)).map { $0.until - $0.start } ?? scene.duration
                print(String(format: "length %@, made in %.0f s", VideoClock.text(length), Date().timeIntervalSince(started)))
            }
        case "parts":
            guard let cache, let sound else { die(usage) }
            wait {
                let started = Date()
                let report = try await VideoSegments.make(edit: edit, scene: only, sound: URL(fileURLWithPath: sound), width: wide,
                                                          cache: URL(fileURLWithPath: cache), jobs: workers) { print("part: \($0)") }
                for w in report.scene.warnings { print("warning: \(w)") }
                let summary: [String: Any] = ["parts": report.files.map(\.path), "sound": report.sound?.path ?? NSNull(), "length": report.length,
                                              "made": report.made, "kept": report.kept, "seconds": Int(Date().timeIntervalSince(started).rounded())]
                let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys, .withoutEscapingSlashes])
                print(String(decoding: data, as: UTF8.self))
            }
        default:
            die(usage)
        }
        exit(0)
    }

    /// Runs async work from this synchronous CLI and exits on failure.
    private static func wait(_ work: @escaping @Sendable () async throws -> Void) {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: Error?
        Task {
            do { try await work() } catch { failure = error }
            done.signal()
        }
        done.wait()
        if let failure { die(failure.localizedDescription) }
    }

    private static func describe(_ error: DecodingError) -> String {
        func path(_ c: DecodingError.Context) -> String {
            c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        }
        switch error {
        case .keyNotFound(let key, let c): return "\(path(c)).\(key.stringValue) is missing"
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
            return "\(path(c)): \(c.debugDescription)"
        @unknown default: return "\(error)"
        }
    }
}
