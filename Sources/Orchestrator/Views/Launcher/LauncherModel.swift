import AppKit
import OrchestratorCore
import SwiftUI

/// One line of the launcher.
struct LauncherRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case calculation(plain: String)
        case app(path: String)
        case file(path: String, isFolder: Bool)
        case window(WindowCommand)
    }

    let id: String
    let title: String
    let subtitle: String
    let kind: Kind
    /// Right side: what it is, or its hotkey.
    let trailing: String
}

struct LauncherSection: Identifiable, Equatable {
    let id: String
    let title: String
    var rows: [LauncherRow]
}

/// What the launcher shows for the typed text. Apps, commands and the
/// calculator answer at once from memory; files come a moment later from
/// the launcher's file index, off main.
@MainActor
final class LauncherModel: ObservableObject {
    @Published var query = "" {
        didSet { if query != oldValue { recompute() } }
    }
    @Published private(set) var sections: [LauncherSection] = []
    @Published var selection: String?
    @Published private(set) var searchingFiles = false
    /// True until the first walk of the home folder ended: no files yet.
    @Published private(set) var indexingFiles = !LauncherFileIndex.shared.isReady
    /// Bumped to give the field the keyboard again.
    @Published private(set) var focusTick = 0

    private var fileTask: Task<Void, Never>?
    private var fileRows: [LauncherRow] = []

    var rows: [LauncherRow] { sections.flatMap(\.rows) }
    var selectedRow: LauncherRow? { rows.first { $0.id == selection } }

    /// A fresh, empty launcher.
    func reset() {
        indexingFiles = !LauncherFileIndex.shared.isReady
        LauncherFileIndex.shared.refreshIfStale { [weak self] in
            self?.indexingFiles = false
            self?.recompute()
        }
        fileRows = []
        if query.isEmpty { recompute() } else { query = "" }
        focusTick += 1
    }

    func move(_ delta: Int) {
        let all = rows
        guard !all.isEmpty else { return }
        let at = all.firstIndex { $0.id == selection } ?? (delta > 0 ? -1 : all.count)
        selection = all[max(0, min(all.count - 1, at + delta))].id
    }

    func recompute() {
        let typed = query.trimmingCharacters(in: .whitespaces)
        let folded = LauncherMatch.fold(typed)
        let usage = LauncherUsage.all()
        let hotkeys = LauncherHotkeys.all()
        func appRow(_ app: LauncherApps.App) -> LauncherRow {
            LauncherRow(id: "app:\(app.path)", title: app.name, subtitle: Self.tilde((app.path as NSString).deletingLastPathComponent),
                        kind: .app(path: app.path), trailing: "Application")
        }
        func commandRow(_ command: WindowCommand) -> LauncherRow {
            LauncherRow(id: "window:\(command.rawValue)", title: command.title, subtitle: "Window Management",
                        kind: .window(command), trailing: hotkeys[LauncherHotkeys.id(for: command)]?.display ?? "Command")
        }
        fileTask?.cancel()
        var out: [LauncherSection] = []
        let apps = LauncherApps.shared.current

        guard !typed.isEmpty else {
            searchingFiles = false
            fileRows = []
            let usual = apps.filter { usage["app:\($0.path)"] != nil }
                .sorted { (usage["app:\($0.path)"] ?? 0) > (usage["app:\($1.path)"] ?? 0) }
                .prefix(6)
            if !usual.isEmpty { out.append(LauncherSection(id: "usual", title: "Suggestions", rows: usual.map(appRow))) }
            selection = nil
            out.append(LauncherSection(id: "windows", title: "Window Management", rows: WindowCommand.allCases.map(commandRow)))
            publish(out)
            return
        }

        if let answer = LauncherCalculator.evaluate(typed) {
            out.append(LauncherSection(id: "calc", title: "Calculator", rows: [
                LauncherRow(id: "calc", title: answer.display, subtitle: typed, kind: .calculation(plain: answer.plain), trailing: "Copy"),
            ]))
        }
        var scored: [(Int, LauncherRow)] = []
        for app in apps {
            guard let score = LauncherMatch.score(query: folded, name: app.folded) else { continue }
            let row = appRow(app)
            scored.append((score + LauncherUsage.boost(usage[row.id] ?? 0), row))
        }
        for command in WindowCommand.allCases {
            let row = commandRow(command)
            let name = LauncherMatch.score(query: folded, name: LauncherMatch.fold(command.title))
            let words = folded.split(separator: " ")
            let byKeyword = words.allSatisfy { command.keywords.contains($0) } ? 250 : nil
            // An app with the same letters goes first.
            guard let score = name.map({ $0 - 60 }) ?? byKeyword else { continue }
            scored.append((score + LauncherUsage.boost(usage[row.id] ?? 0), row))
        }
        scored.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1.title < $1.1.title }
        let top = scored.prefix(9).map(\.1)
        if !top.isEmpty { out.append(LauncherSection(id: "results", title: "Results", rows: top)) }
        // The last files stay while the next search runs, minus the ones
        // that no longer match.
        let kept = fileRows.filter { LauncherMatch.score(query: folded, name: LauncherMatch.fold($0.title)) != nil }
        if !kept.isEmpty { out.append(LauncherSection(id: "files", title: "Files", rows: kept)) }
        // New text: back to the best row.
        selection = nil
        publish(out)

        guard typed.count >= 2 else { searchingFiles = false; fileRows = []; return }
        searchingFiles = true
        fileTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            let hits = await LauncherFileIndex.shared.search(typed)
            guard !Task.isCancelled, let self else { return }
            self.fileRows = hits.map { hit in
                LauncherRow(id: "file:\(hit.path)", title: hit.name, subtitle: Self.tilde((hit.path as NSString).deletingLastPathComponent),
                            kind: .file(path: hit.path, isFolder: hit.isFolder), trailing: hit.isFolder ? "Folder" : "File")
            }
            var next = self.sections.filter { $0.id != "files" }
            if !self.fileRows.isEmpty { next.append(LauncherSection(id: "files", title: "Files", rows: self.fileRows)) }
            self.searchingFiles = false
            self.publish(next)
        }
    }

    private func publish(_ next: [LauncherSection]) {
        if next != sections { sections = next }
        let all = next.flatMap(\.rows)
        if selection == nil || !all.contains(where: { $0.id == selection }) { selection = all.first?.id }
    }

    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

/// File and app icons for the rows, kept so a list redraw doesn't ask again.
@MainActor
enum LauncherIcons {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(_ path: String) -> NSImage {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}
