import Foundation
import OrchestratorShared

/// A project's docs settings: `<App Support>/<namespace>/project-docs/<project id>.json`.
/// Never in `state.json`.
public struct DocsSettings: Codable, Equatable, Sendable {
    public static let defaultFolder = "project-docs"
    /// Where the docs were when the default branch tracked them (`migrate`'s source).
    public static let legacyFolder = "docs"

    /// The docs folder, relative to the main checkout.
    public var folder: String
    /// The operator dismissed the notice about what a migration left behind
    /// (`DocsLeftovers`); it stays away until the next migrate or "Check again".
    public var leftoversDismissed: Bool

    public init(folder: String = DocsSettings.defaultFolder, leftoversDismissed: Bool = false) {
        self.folder = folder
        self.leftoversDismissed = leftoversDismissed
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try values.decodeIfPresent(String.self, forKey: .folder)
        folder = stored.flatMap(DocsSettings.normalizedFolder) ?? DocsSettings.defaultFolder
        leftoversDismissed = try values.decodeIfPresent(Bool.self, forKey: .leftoversDismissed) ?? false
    }

    /// `<App Support>/<namespace>/project-docs`.
    public static func defaultDirectory() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("project-docs", isDirectory: true)
    }

    public static func url(projectID: UUID, directory: URL? = nil) -> URL {
        (directory ?? defaultDirectory()).appendingPathComponent("\(projectID.uuidString).json")
    }

    /// The project's settings; the defaults when the file is missing or unreadable.
    public static func load(projectID: UUID, directory: URL? = nil) -> DocsSettings {
        guard let data = try? Data(contentsOf: url(projectID: projectID, directory: directory)),
              let settings = try? JSONDecoder().decode(DocsSettings.self, from: data) else { return DocsSettings() }
        return settings
    }

    /// Writes the settings. Throws `DocsCheckoutError.invalidFolder` for a
    /// folder that isn't a plain relative path.
    public func save(projectID: UUID, directory: URL? = nil) throws {
        guard let folder = DocsSettings.normalizedFolder(folder) else {
            throw DocsCheckoutError.invalidFolder(self.folder)
        }
        let target = DocsSettings.url(projectID: projectID, directory: directory)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(DocsSettings(folder: folder, leftoversDismissed: leftoversDismissed)).write(to: target, options: .atomic)
    }

    /// `folder` as a clean relative path (`docs`, `project/docs`), or nil when
    /// it could leave the checkout or name git's own folder.
    public static func normalizedFolder(_ folder: String) -> String? {
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~"), !trimmed.contains("\\") else { return nil }
        let parts = trimmed.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }
        for part in parts {
            if part == "." || part == ".." || part == ".git" || part.hasPrefix("-") { return nil }
            if part.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return nil }
            // The folder goes into info/exclude as a pattern: no glob characters.
            if part.contains(where: { "*?[]!#".contains($0) }) { return nil }
        }
        return parts.joined(separator: "/")
    }
}
