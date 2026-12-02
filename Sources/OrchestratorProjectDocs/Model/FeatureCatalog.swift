import Foundation

/// One feature folder, as the Features list shows it.
public struct Feature: Sendable, Equatable, Identifiable {
    /// The folder's name: kebab-case, stable.
    public let id: String
    /// The `# ` heading of `feature.md`, else the id.
    public let title: String
    /// `**Started**: YYYY-MM-DD HH:MM` (or the date alone); empty when not set.
    public let started: String
    /// `**Status**: <state>`; empty when not set.
    public let status: String
    /// The status starts with "Done".
    public let isDone: Bool
    /// `features/<id>/`.
    public let folder: URL
}

/// One screen of a feature's Design tab.
public struct DesignScreen: Sendable, Equatable, Identifiable {
    /// Path inside the feature folder: `design/01-cms-overview.html`.
    public let file: String
    /// "Cms overview": the file name without its number, dashes as spaces.
    public let label: String
    public var id: String { file }
}

/// One tab of a feature.
public struct FeatureTab: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case info, design, how, decisions, security, tasks, issues
        /// Any other `.md` in the folder (`contract.md`, `spike.md`, `qa-report.md`).
        case extra
    }

    /// `info`, `design`, `how`, `decisions`, `security`, `tasks`, `issues`; an extra tab's file name without `.md`.
    public let id: String
    public let kind: Kind
    public let label: String
    /// Path inside the feature folder; nil for Design, whose files are `screens`.
    public let file: String?
    /// The Design tab's screens, sorted by file name; empty for every other tab.
    public let screens: [DesignScreen]
    /// The tab's file (or, for Design, any screen) isn't there yet.
    public let isMissing: Bool
}

/// The feature folders of a docs folder: `<docs>/features/*`.
public struct FeatureCatalog: Sendable {
    /// The comments file in a feature folder; never a tab.
    public static let commentsFile = "comments.json"

    public let docs: URL
    public var featuresFolder: URL { docs.appendingPathComponent("features", isDirectory: true) }

    public init(docs: URL) {
        self.docs = docs
    }

    // MARK: Ids

    private static let idPattern = Rx(#"\A[a-z0-9][a-z0-9-]*\z"#)

    /// Kebab-case (`a-z`, `0-9`, `-`, not starting with `-`), so an id can never leave the features folder.
    public static func isValidID(_ id: String) -> Bool { idPattern.test(id) }

    /// `features/<id>/`, whether it exists or not. Throws on an id that isn't kebab-case.
    public func folder(of id: String) throws -> URL {
        guard Self.isValidID(id) else { throw DocsModelError.invalidFeatureID(id) }
        return featuresFolder.appendingPathComponent(id, isDirectory: true)
    }

    /// `features/<id>/` when it is there. Throws `noFeature` otherwise.
    public func existingFolder(of id: String) throws -> URL {
        let folder = try folder(of: id)
        guard DocsText.isDirectory(folder) else { throw DocsModelError.noFeature(id) }
        return folder
    }

    // MARK: List

    /// Every feature, newest first by `started`; a feature without a start date goes last. Ties by title.
    public func list() -> [Feature] {
        let features = DocsText.names(in: featuresFolder)
            .filter { !$0.hasPrefix(".") && DocsText.isDirectory(featuresFolder.appendingPathComponent($0)) }
            .map(read)
        return DocsText.stableSorted(features) { a, b in
            let byStart = DocsText.localeCompare(b.started, a.started)
            return byStart == .orderedSame ? DocsText.localeCompare(a.title, b.title) : byStart
        }
    }

    /// One feature, or nil when its folder is missing or the id is not valid.
    public func feature(_ id: String) -> Feature? {
        guard let folder = try? existingFolder(of: id) else { return nil }
        return read(folder.lastPathComponent)
    }

    private static let heading = Rx(#"^#\s+(.+)$"#, .anchorsMatchLines)
    private static let startedLine = Rx(#"\*\*Started\*\*:\s*(\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?)"#)
    private static let statusLine = Rx(#"\*\*Status\*\*:\s*([^\n]+)"#)
    private static let donePrefix = Rx(#"^done\b"#, .caseInsensitive)

    private func read(_ id: String) -> Feature {
        let folder = featuresFolder.appendingPathComponent(id, isDirectory: true)
        var title = id, started = "", status = ""
        if let text = DocsText.read(folder.appendingPathComponent("feature.md")) {
            if let found = Self.heading.first(text)?[1].map(DocsText.trim), !found.isEmpty { title = found }
            started = Self.startedLine.first(text)?[1] ?? ""
            status = Self.statusLine.first(text)?[1].map(DocsText.trim) ?? ""
        }
        return Feature(id: id, title: title, started: started, status: status, isDone: Self.donePrefix.test(status), folder: folder)
    }

    // MARK: Tabs

    private static let fixedTabs: [(kind: FeatureTab.Kind, label: String, file: String?)] = [
        (.info, "Feature information", "feature.md"),
        (.design, "Design", nil),
        (.how, "How it works", "how-it-works.html"),
        (.decisions, "Decisions", "decisions.md"),
        (.security, "Security", "security.md"),
        (.tasks, "Tasks", "tasks.md"),
        (.issues, "Resolved issues", "resolved-issues.md"),
    ]

    /// A feature's tabs: the fixed ones in order (present or not; Tasks only when an older
    /// folder has a `tasks.md`, since the template no longer makes one), then one per other
    /// top-level `.md` file, by name. Throws when the feature has no folder.
    public func tabs(of id: String) throws -> [FeatureTab] {
        let folder = try existingFolder(of: id)
        let files = Self.files(in: folder)
        let present = Set(files)
        let screens = files.filter { $0.hasPrefix("design/") && $0.hasSuffix(".html") }.sorted().map {
            DesignScreen(file: $0, label: Self.screenLabel($0))
        }
        var tabs = Self.fixedTabs.filter { $0.kind != .tasks || present.contains("tasks.md") }.map { tab in
            FeatureTab(
                id: tab.kind.rawValue, kind: tab.kind, label: tab.label, file: tab.file,
                screens: tab.kind == .design ? screens : [],
                isMissing: tab.file.map { !present.contains($0) } ?? screens.isEmpty
            )
        }
        let known = Set(Self.fixedTabs.compactMap(\.file))
        for file in files.sorted() where !file.contains("/") && file.hasSuffix(".md") && !known.contains(file) {
            let name = String(file.dropLast(3))
            tabs.append(FeatureTab(id: name, kind: .extra, label: Self.sentence(name), file: file, screens: [], isMissing: false))
        }
        return tabs
    }

    /// Every file under a feature folder, as paths relative to it. Hidden entries and the
    /// top-level `comments.json` are left out.
    static func files(in folder: URL, prefix: String = "") -> [String] {
        var out: [String] = []
        for name in DocsText.names(in: folder) where !name.hasPrefix(".") && !(prefix.isEmpty && name == commentsFile) {
            let url = folder.appendingPathComponent(name)
            if DocsText.isDirectory(url) {
                out += files(in: url, prefix: prefix + name + "/")
            } else {
                out.append(prefix + name)
            }
        }
        return out
    }

    private static let leadingNumber = Rx(#"^\d+[-_]"#)

    // "design/01-cms-analytics-overview.html" → "Cms analytics overview".
    private static func screenLabel(_ file: String) -> String {
        sentence(leadingNumber.replace(String(file.dropFirst("design/".count).dropLast(".html".count)), with: ""))
    }

    // "qa-report" → "Qa report".
    private static func sentence(_ name: String) -> String {
        let spaced = name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
}
