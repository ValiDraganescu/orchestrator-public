import Combine
import Foundation

/// How the file viewer shows a file that has both text and a rendering
/// (Markdown, SVG, CSV, JSON).
public enum FileViewMode: String, Codable, CaseIterable, Sendable {
    /// The text alone (Markdown's editor, SVG's source).
    case editor
    /// Text on the left, rendering on the right.
    case split
    case preview
}

/// The file viewer's per-type display choices, remembered across files and
/// launches (`UserDefaults`). These are preferences about kinds of files,
/// not navigation state of a place, so they are app-wide.
///
/// - **Soft wrap** is remembered per file type: the lowercased extension, or
///   the file name when it has none (`Makefile`). Toggling it on one `.js`
///   file wraps every `.js` file. Until toggled, prose wraps (Markdown,
///   SVG, plain text, logs, CSV) and code doesn't.
/// - **View mode** is remembered per `FileKind` (Markdown, SVG, CSV, JSON);
///   each starts in Preview.
/// - **Split fraction**: the text side's share of the side-by-side view.
@MainActor
public final class EditorViewPreferences: ObservableObject {
    public static let shared = EditorViewPreferences()

    @Published private var wraps: [String: Bool]
    @Published private var modes: [String: FileViewMode]
    @Published public private(set) var splitFraction: Double

    private let defaults: UserDefaults
    private static let wrapKey = "fileViewer.softWrap"
    private static let modeKey = "fileViewer.viewMode"
    private static let splitKey = "fileViewer.splitFraction"

    /// File types that wrap by default.
    static let proseTypes: Set<String> = [
        "md", "markdown", "mdx", "svg", "txt", "text", "log", "out", "csv", "tsv", "tab", "psv", "rst", "adoc", "org",
    ]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        wraps = defaults.dictionary(forKey: Self.wrapKey) as? [String: Bool] ?? [:]
        let storedModes = defaults.dictionary(forKey: Self.modeKey) as? [String: String] ?? [:]
        modes = storedModes.compactMapValues(FileViewMode.init(rawValue:))
        let fraction = defaults.double(forKey: Self.splitKey)
        splitFraction = fraction > 0 ? Self.clamp(fraction) : 0.5
    }

    /// The type a soft-wrap choice is remembered under.
    public nonisolated static func fileType(for path: String) -> String {
        let name = (path as NSString).lastPathComponent.lowercased()
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? name : ext
    }

    /// How the type reads in the toggle's tooltip: ".js files", "Makefile".
    public nonisolated static func fileTypeLabel(for path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? name : ".\(ext.lowercased()) files"
    }

    /// Whether `path` soft-wraps. `isCode` says the editor highlights it as
    /// code (a file with no grammar is plain text, and wraps by default).
    public func wraps(path: String, isCode: Bool) -> Bool {
        let type = Self.fileType(for: path)
        return wraps[type] ?? (Self.proseTypes.contains(type) || !isCode)
    }

    public func setWraps(_ value: Bool, path: String) {
        wraps[Self.fileType(for: path)] = value
        defaults.set(wraps, forKey: Self.wrapKey)
    }

    public func mode(for kind: FileKind) -> FileViewMode {
        modes[kind.rawValue] ?? .preview
    }

    public func setMode(_ mode: FileViewMode, for kind: FileKind) {
        modes[kind.rawValue] = mode
        defaults.set(modes.mapValues(\.rawValue), forKey: Self.modeKey)
    }

    public func setSplitFraction(_ fraction: Double) {
        splitFraction = Self.clamp(fraction)
        defaults.set(splitFraction, forKey: Self.splitKey)
    }

    static func clamp(_ fraction: Double) -> Double {
        min(max(fraction, 0.2), 0.8)
    }
}
