import Foundation

/// How the file viewer shows a file, from its extension. Anything not
/// listed is text; text that turns out not to be UTF-8 (or is too large to
/// edit) falls back to Quick Look in the viewer.
public enum FileKind: String, Equatable, Sendable {
    case text
    case markdown
    /// Delimited tables (`.csv`, `.tsv`): a table, with the text one
    /// toggle away.
    case csv
    /// A collapsible tree, with the text one toggle away and a formatter.
    case json
    /// Raster images (and icons), decoded by ImageIO.
    case image
    /// Rendered like an image, with its source one toggle away.
    case svg
    case pdf
    case video
    case audio

    public static func of(path: String) -> FileKind {
        let ext = (path as NSString).pathExtension.lowercased()
        if let kind = byExtension[ext] { return kind }
        return .text
    }

    /// The app's player (Audio tab) plays it: audio, and video with its
    /// picture on the tab.
    public var isPlayable: Bool { self == .audio || self == .video }

    /// Shown in a preview rather than the editor.
    public var isMedia: Bool {
        switch self {
        case .image, .svg, .pdf, .video, .audio: return true
        case .text, .markdown, .csv, .json: return false
        }
    }

    /// Text with a rendering beside it: Editor only / Editor and Preview /
    /// Preview only.
    public var hasViewModes: Bool {
        switch self {
        case .markdown, .svg, .csv, .json: return true
        case .text, .image, .pdf, .video, .audio: return false
        }
    }

    private static let byExtension: [String: FileKind] = {
        var map: [String: FileKind] = ["md": .markdown, "markdown": .markdown, "svg": .svg, "pdf": .pdf]
        for ext in ["csv", "tsv", "tab", "psv"] { map[ext] = .csv }
        // Not `.json5`: its unquoted keys aren't JSON.
        for ext in ["json", "jsonc", "geojson", "webmanifest", "har"] { map[ext] = .json }
        for ext in ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "avif", "bmp", "tif", "tiff", "ico", "icns", "psd", "tga"] {
            map[ext] = .image
        }
        // What AVFoundation plays; mkv / avi / ogg fall through to Quick Look.
        for ext in ["mp4", "mov", "m4v", "3gp", "3g2"] { map[ext] = .video }
        for ext in ["mp3", "m4a", "m4b", "wav", "aif", "aiff", "aifc", "aac", "caf", "flac", "amr"] { map[ext] = .audio }
        return map
    }()
}
