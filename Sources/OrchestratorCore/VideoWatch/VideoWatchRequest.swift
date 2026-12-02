import CryptoKit
import Foundation
import OrchestratorShared

/// One `watch_video` call, validated: the source plus every crv option that
/// changes the analysis. Two requests with the same `cacheKey` produce the
/// same output folder, so a follow-up question about a video never
/// re-downloads or re-extracts it.
public struct VideoWatchRequest: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case url(String)
        /// Absolute path. `orc mcp` resolves a relative path against the
        /// caller's cwd before relaying.
        case file(String)

        public var display: String {
            switch self {
            case .url(let s), .file(let s): return s
            }
        }
    }

    public var source: Source
    public var from: String?
    public var to: String?
    public var maxFrames: Int?
    public var frameWidth: Int?
    public var scene: Double?
    public var dedupThreshold: Double?
    public var adaptive = false
    public var textAnchors = false
    public var grid = false
    public var transcribe = true
    /// Picks the caption track and the Parakeet model; never reaches crv,
    /// which no longer transcribes.
    public var language = "auto"
    public var why: String?
    public var cookiesFromBrowser: String?

    static let cookieBrowsers: Set<String> = ["chrome", "safari", "firefox", "edge", "brave", "chromium"]

    public init(source: Source) { self.source = source }

    /// Parses the control-command args. Every bound is checked here so crv
    /// never sees a value that could turn into a surprise flag.
    public init(args: [String: AnyCodable]?) throws {
        let args = args ?? [:]
        guard let raw = args["source"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            throw VideoWatchError.invalid("source required (a video URL or a local file path)")
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            source = .url(raw)
        } else {
            let path = (raw as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else {
                throw VideoWatchError.invalid("source must be an http(s) URL or an absolute file path: \(raw)")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
                throw VideoWatchError.invalid("no video file at \(path)")
            }
            source = .file((path as NSString).standardizingPath)
        }

        from = try Self.timecode(args["from"]?.string, name: "from")
        to = try Self.timecode(args["to"]?.string, name: "to")
        maxFrames = try Self.int(args["max_frames"], name: "max_frames", in: 1...2000)
        frameWidth = try Self.int(args["frame_width"], name: "frame_width", in: 160...3840)
        scene = try Self.double(args["scene"], name: "scene", in: 0.01...1)
        dedupThreshold = try Self.double(args["dedup_threshold"], name: "dedup_threshold", in: 0...100)
        adaptive = args["adaptive"]?.bool ?? false
        textAnchors = args["text_anchors"]?.bool ?? false
        grid = args["grid"]?.bool ?? false
        transcribe = args["transcribe"]?.bool ?? true

        if let lang = args["language"]?.string?.lowercased(), !lang.isEmpty {
            guard lang == "auto" || lang.range(of: "^[a-z]{2,3}$", options: .regularExpression) != nil else {
                throw VideoWatchError.invalid("language must be `auto` or an ISO code like `en`: \(lang)")
            }
            language = lang
        }
        if let w = args["why"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty {
            why = String(w.prefix(500))
        }
        if let browser = args["cookies_from_browser"]?.string?.lowercased(), !browser.isEmpty {
            guard Self.cookieBrowsers.contains(browser) else {
                throw VideoWatchError.invalid("cookies_from_browser must be one of \(Self.cookieBrowsers.sorted().joined(separator: ", "))")
            }
            cookiesFromBrowser = browser
        }
    }

    /// crv argv after the executable. `input` is the local video
    /// (`VideoWatchMedia` downloads URLs first); `transcribe` is false when no
    /// subtitle track exists, so crv doesn't go looking for a Whisper it
    /// doesn't have. The input goes last, behind `--`, so a path starting
    /// with `-` can never be read as a flag.
    public func crvArguments(outputDirectory: String, input: String, transcribe: Bool) -> [String] {
        var a = ["-o", outputDirectory, "--overwrite"]
        if let from { a += ["--from", from] }
        if let to { a += ["--to", to] }
        if let maxFrames { a += ["--max-frames", String(maxFrames)] }
        if let frameWidth { a += ["--frame-width", String(frameWidth)] }
        if let scene { a += ["--scene", Self.number(scene)] }
        if let dedupThreshold { a += ["--dedup-threshold", Self.number(dedupThreshold)] }
        if adaptive { a.append("--adaptive") }
        if textAnchors { a.append("--text-anchors") }
        if grid { a.append("--grid") }
        if !transcribe { a.append("--no-transcribe") }
        if let why { a += ["--why", why] }
        a += ["--", input]
        return a
    }

    /// Stable 16-hex key over everything that changes the output. A local
    /// file also keys on its size + mtime, so re-exporting a recording under
    /// the same name is analysed afresh.
    public var cacheKey: String {
        var identity = source.display
        if case .file(let path) = source,
           let attrs = try? FileManager.default.attributesOfItem(atPath: path) {
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            identity += "|\(size)|\(Int(mtime))"
        }
        let options = crvArguments(outputDirectory: "", input: "", transcribe: transcribe).dropFirst(2).dropLast(2)
        let fields = [identity, "lang=\(language)", "cookies=\(cookiesFromBrowser ?? "")"] + options
        let digest = SHA256.hash(data: Data(fields.joined(separator: "\u{1F}").utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Seconds for a validated timecode (`90`, `1:30`, `0:01:30.5`).
    static func seconds(_ timecode: String) -> Double {
        timecode.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }

    private static func timecode(_ value: String?, name: String) throws -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        guard v.range(of: #"^\d+(:\d{1,2}){0,2}(\.\d+)?$"#, options: .regularExpression) != nil else {
            throw VideoWatchError.invalid("\(name) must be a timecode like 90, 1:30 or 0:01:30.5: \(v)")
        }
        return v
    }

    private static func int(_ value: AnyCodable?, name: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let value, !(value.value is NSNull) else { return nil }
        guard let d = value.double, d.rounded() == d, range.contains(Int(d)) else {
            throw VideoWatchError.invalid("\(name) must be an integer in \(range.lowerBound)…\(range.upperBound)")
        }
        return Int(d)
    }

    private static func double(_ value: AnyCodable?, name: String, in range: ClosedRange<Double>) throws -> Double? {
        guard let value, !(value.value is NSNull) else { return nil }
        guard let d = value.double, range.contains(d) else {
            throw VideoWatchError.invalid("\(name) must be a number in \(number(range.lowerBound))…\(number(range.upperBound))")
        }
        return d
    }

    static func number(_ d: Double) -> String {
        d.rounded() == d ? String(Int(d)) : String(d)
    }
}

public enum VideoWatchError: Error, Equatable {
    case invalid(String)
    case runtime(String)
    case failed(String)

    public var message: String {
        switch self {
        case .invalid(let m), .runtime(let m), .failed(let m): return m
        }
    }
}
