import Foundation

/// What `FeatureCatalog.create` did, as paths inside the feature folder.
public struct FeatureCreation: Sendable, Equatable {
    public let folder: URL
    /// Files written from the template.
    public let written: [String]
    /// Template files left alone because the folder had them already.
    public let kept: [String]
}

extension FeatureCatalog {
    /// The bundled feature template (`Resources/template/feature`).
    static var bundledTemplate: URL? {
        Bundle.docsResources.url(forResource: "feature", withExtension: nil, subdirectory: "Resources/template")
            ?? Bundle.docsResources.url(forResource: "feature", withExtension: nil, subdirectory: "template")
    }

    /// Creates `features/<id>/` from the bundled template. Never overwrites a file, so it also
    /// fills in what an older folder lacks; a folder that has a `design/` keeps it as it is.
    ///
    /// - `title`: the `# ` heading; default: the id as a sentence ("mcp-preview" → "Mcp preview").
    /// - `summary`: the line under the heading; default: a placeholder comment.
    /// - `now`: the `**Started**` time, written in local time to the minute.
    @discardableResult
    public func create(feature id: String, title: String? = nil, summary: String? = nil, now: Date = Date()) throws -> FeatureCreation {
        let folder = try folder(of: id)
        guard let template = Self.bundledTemplate, DocsText.isDirectory(template) else { throw DocsModelError.templateMissing }
        let files = FileManager.default
        let designExists = DocsText.exists(folder.appendingPathComponent("design"))
        let titleText = title.map(DocsText.trim).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultTitle(id)
        let summaryText = summary.map(DocsText.trim).flatMap { $0.isEmpty ? nil : $0 } ?? "<!-- One sentence: what this feature adds. -->"
        let date = Self.startedStamp(now)

        var written: [String] = [], kept: [String] = []
        for relative in Self.templateFiles(in: template) {
            let destination = folder.appendingPathComponent(relative)
            if DocsText.exists(destination) || (relative.hasPrefix("design/") && designExists) {
                kept.append(relative)
                continue
            }
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let source = template.appendingPathComponent(relative)
            if relative.hasSuffix(".md") || relative.hasSuffix(".html"), let text = DocsText.read(source) {
                // The pages link the app's assets as `<docs>/app/<name>`: the page server answers
                // any `app/page.css`, `app/diagram.js` and `app/tokens.css` from the bundle or the profile.
                let app = String(repeating: "../", count: relative.split(separator: "/").count + 1) + "app/"
                let filled = text
                    .replacingOccurrences(of: "__TITLE__", with: titleText)
                    .replacingOccurrences(of: "__SUMMARY__", with: summaryText)
                    .replacingOccurrences(of: "__SLUG__", with: id)
                    .replacingOccurrences(of: "__DATE__", with: date)
                    .replacingOccurrences(of: "__TOKENS_CSS__", with: app + "tokens.css")
                    .replacingOccurrences(of: "__PAGE_CSS__", with: app + "page.css")
                    .replacingOccurrences(of: "__DIAGRAM_JS__", with: app + "diagram.js")
                // Not `.atomic`: the destination was just checked to be absent, and
                // `.withoutOverwriting` refuses it if something appeared in between.
                try Data(filled.utf8).write(to: destination, options: .withoutOverwriting)
            } else {
                try files.copyItem(at: source, to: destination)
            }
            written.append(relative)
        }
        return FeatureCreation(folder: folder, written: written, kept: kept)
    }

    // Every file of the template, hidden ones included (`shots/.gitkeep`), as relative paths.
    private static func templateFiles(in folder: URL, prefix: String = "") -> [String] {
        var out: [String] = []
        for name in DocsText.names(in: folder) where name != ".DS_Store" {
            let url = folder.appendingPathComponent(name)
            if DocsText.isDirectory(url) {
                out += templateFiles(in: url, prefix: prefix + name + "/")
            } else {
                out.append(prefix + name)
            }
        }
        return out
    }

    static func defaultTitle(_ id: String) -> String {
        let spaced = id.replacingOccurrences(of: "-", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    // Local time, minute precision: the list sorts features by it, newest first.
    static func startedStamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d-%02d-%02d %02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }
}
