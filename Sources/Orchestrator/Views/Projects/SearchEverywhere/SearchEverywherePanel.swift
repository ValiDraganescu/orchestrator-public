import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The Search Everywhere popup: scope tabs, the query, the results and a
/// key-hint footer.
///
///   ┌ All  Files 4  Text 40              ▪ orchestrator  ☐ Ignored files ┐
///   │ ⌕ git*chang                     4 names · 40 lines in 8 files · 23 ms │
///   │ NAME MATCHES 4 ─────────────────────────────────────────────────── │
///   │ ▸ GitChanges.swift  Sources/OrchestratorCore/GitChanges   U +262 14 │
///   │ TEXT MATCHES 4 files ────────────────────────────────────────────── │
///   │ ▾ ProjectWorkspaceSidebar.swift  Sources/…/Projects            2 │
///   │      80  let changes = workspace.gitChanges(for: path)              │
///   └ ↑↓ select  ↵ open  ⇥ All · Files · Text  esc close   ↵ opens … ┘
///
/// Keys come from `SearchEverywhereOverlay`'s monitor; the field only
/// edits the query.
struct SearchEverywherePanel: View {
    @ObservedObject var model: SearchEverywhereModel
    /// The checkout searched, as the scope chip shows it.
    let scopeLabel: String
    let scopeColor: Color
    /// Git marks by absolute path.
    let marks: [String: GitChangesModel.Mark]
    let onActivate: (SearchRow) -> Void

    static let width: CGFloat = 780
    private static let resultsHeight: CGFloat = 440

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            field
            Divider()
            results
                .frame(height: Self.resultsHeight)
            Divider()
            footer
        }
        .frame(width: Self.width)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // Floats over the window, Spotlight style: the system's glass
        // (it brings its own edge and shadow).
        .glassPanel(cornerRadius: 18)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            ForEach(SearchEverywhereModel.Scope.allCases) { scope in
                Button { model.scope = scope } label: {
                    HStack(spacing: 5) {
                        Text(scope.rawValue)
                            .scaledFont(.system(size: 12, weight: model.scope == scope ? .semibold : .regular))
                        if let count = count(for: scope) {
                            Text(count)
                                .scaledFont(.system(size: 10.5))
                                .foregroundStyle(AppShellTokens.secondaryInk)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(model.scope == scope ? Color.primary.opacity(0.12) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.scope == scope ? Color.primary : Color.secondary)
            }
            typeFilter
                .padding(.leading, 8)
            Spacer()
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(scopeColor).frame(width: 7, height: 7)
                Text(scopeLabel)
                    .scaledFont(.system(size: 11))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .help("Searching this checkout")
            Toggle(isOn: $model.includeIgnored) {
                Text("Ignored files").scaledFont(.system(size: 11))
            }
            .toggleStyle(.checkbox)
            .foregroundStyle(AppShellTokens.secondaryInk)
            .padding(.leading, 8)
            .help("Also search files .gitignore excludes")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    /// Narrows names and text to some file types (the query never matches
    /// extensions unless it has a `.`). Multi-select; the menu reopens per
    /// pick, the × clears.
    private var typeFilter: some View {
        HStack(spacing: 2) {
            Menu {
                Button("All Types") { model.types = [] }
                Divider()
                ForEach(model.typeCounts.prefix(40)) { item in
                    Toggle(isOn: Binding(
                        get: { model.types.contains(item.type) },
                        set: { on in
                            if on { model.types.insert(item.type) } else { model.types.remove(item.type) }
                        }
                    )) {
                        Text("\(item.label)   \(item.count)")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .scaledFont(.system(size: 10, weight: .semibold))
                    Text(typeFilterLabel)
                        .scaledFont(.system(size: 11.5))
                        .lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(model.types.isEmpty ? Color.secondary : Color.primary)
            .help("Only search some file types")
            if !model.types.isEmpty {
                Button { model.types = [] } label: {
                    Image(systemName: "xmark.circle.fill")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("All types")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(model.types.isEmpty ? Color.clear : Color.accentColor.opacity(0.22))
        )
    }

    private var typeFilterLabel: String {
        let picked = model.typeCounts.filter { model.types.contains($0.type) }.map(\.label)
        switch picked.count {
        case 0: return "All types"
        case 1, 2: return picked.joined(separator: ", ")
        default: return "\(picked[0]), \(picked[1]) +\(picked.count - 2)"
        }
    }

    private func count(for scope: SearchEverywhereModel.Scope) -> String? {
        guard !trimmedQuery.isEmpty else { return nil }
        switch scope {
        case .all: return nil
        case .files: return "\(model.status.nameCount)"
        case .text: return "\(model.status.lineCount)"
        }
    }

    private var trimmedQuery: String { model.query.trimmingCharacters(in: .whitespaces) }

    // MARK: Field

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .scaledFont(.system(size: 15, weight: .medium))
                .foregroundStyle(AppShellTokens.secondaryInk)
            // Reopening selects the last query, so typing replaces it.
            SearchQueryField(text: $model.query, placeholder: "Search file names and text", fontSize: 16, selectTick: model.selectQueryTick)
            if model.status.searching {
                ProgressView().controlSize(.small)
            }
            Text(statusText)
                .scaledFont(.system(size: 11.5))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var statusText: String {
        guard !trimmedQuery.isEmpty else { return "" }
        let s = model.status
        var parts = ["\(s.nameCount) \(s.nameCount == 1 ? "name" : "names")"]
        if s.textFileCount > 0 || !s.searching {
            parts.append("\(s.lineCount) \(s.lineCount == 1 ? "line" : "lines") in \(s.textFileCount) \(s.textFileCount == 1 ? "file" : "files")")
        }
        if let ms = s.milliseconds, !s.searching { parts.append("\(ms) ms") }
        return parts.joined(separator: " · ")
    }

    // MARK: Results

    @ViewBuilder
    private var results: some View {
        if model.rows.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.rows) { row in
                            rowView(row).id(row.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: model.selection) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            if trimmedQuery.isEmpty {
                Image(systemName: "magnifyingglass")
                    .scaledFont(.system(size: 30, weight: .light))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                Text("Search file names and their text in \(scopeLabel)")
                    .scaledFont(.system(size: 13))
                Text("*  any run     ?  one character     gcm  →  GitChangesModel")
                    .scaledFont(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            } else if model.status.searching {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "questionmark.text.page")
                    .scaledFont(.system(size: 30, weight: .light))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                Text("Nothing matches \(Text(trimmedQuery).foregroundStyle(Color.orange))")
                    .scaledFont(.system(size: 14))
                Text("Searched \(model.status.indexedFiles.formatted()) file names and their text in \(scopeLabel)\(model.types.isEmpty ? "" : ", \(typeFilterLabel) only")")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                if !model.types.isEmpty {
                    Button("All types") { model.types = [] }
                        .padding(.top, 6)
                } else if !model.includeIgnored {
                    Button("Include ignored files") { model.includeIgnored = true }
                        .controlSize(.regular)
                        .padding(.top, 6)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func rowView(_ row: SearchRow) -> some View {
        let selected = row.id == model.selection
        switch row.kind {
        case .section(let title, let detail):
            HStack(spacing: 8) {
                Text(title.uppercased())
                    .scaledFont(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                Text(detail)
                    .scaledFont(.system(size: 10))
                VStack { Divider() }
            }
            .foregroundStyle(AppShellTokens.secondaryInk)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)
        case .note(let text):
            Text(text)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .padding(.horizontal, 40)
                .padding(.vertical, 4)
        case .file(let info):
            selectable(row, selected: selected, height: 28) {
                FileResultRow(info: info, mark: marks[model.checkout + "/" + info.path], selected: selected) {
                    model.toggleExpanded(info.path)
                }
            }
        case .line(_, let hit):
            selectable(row, selected: selected, height: 22) {
                LineResultRow(hit: hit, selected: selected)
            }
        case .more(_, let count, let truncated):
            selectable(row, selected: selected, height: 22) {
                Text("\(count)\(truncated ? "+" : "") more \(count == 1 ? "line" : "lines")")
                    .scaledFont(.system(size: 11.5))
                    .foregroundStyle(selected ? Color.white : Color.accentColor)
                    .padding(.leading, 86)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .recentQuery(let query):
            selectable(row, selected: selected, height: 26) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                    Text(query)
                        .scaledFont(.system(size: 12.5, design: .monospaced))
                    Spacer()
                }
                .padding(.leading, 20)
            }
        }
    }

    /// Click selects; a double click (or ↵) opens.
    private func selectable<Content: View>(_ row: SearchRow, selected: Bool, height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(height: height)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Color.accentColor : Color.clear)
            )
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .onTapGesture {
                model.selection = row.id
                if NSApp.currentEvent?.clickCount == 2 { onActivate(row) }
            }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            keyHint("↑↓", "select")
            keyHint("↵", "open")
            keyHint("⇥", "All · Files · Text")
            keyHint("esc", "close")
            Spacer(minLength: 12)
            Text(footerText)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.05), in: Rectangle())
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .scaledFont(.system(size: 10, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)))
            Text(label)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private var footerText: String {
        if let row = model.selectedRow {
            switch row.kind {
            case .file(let info): return "↵ opens \(info.name)"
            case .line(let path, let hit): return "↵ opens \((path as NSString).lastPathComponent) at line \(hit.line)"
            case .more: return "↵ shows every line"
            case .recentQuery(let q): return "↵ searches \(q)"
            case .section, .note: break
            }
        }
        let files = model.status.indexedFiles.formatted()
        let truncated = model.status.indexTruncated ? " (first \(FileIndex.limit.formatted()))" : ""
        return model.includeIgnored ? "\(files) files\(truncated) · ignored files included" : "\(files) files\(truncated) · .gitignore respected"
    }
}

/// A file: chevron (when it has text hits), icon, name and folder with the
/// matched characters picked out, git mark, hit count.
private struct FileResultRow: View {
    let info: FileRowInfo
    let mark: GitChangesModel.Mark?
    let selected: Bool
    let onToggle: () -> Void

    var body: some View {
        let icon = FileTreeModel.icon(forName: info.name, isDirectory: false)
        HStack(spacing: 7) {
            if let expanded = info.expanded {
                Button(action: onToggle) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .scaledFont(.system(size: 8, weight: .bold))
                        .frame(width: 12, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
            } else {
                Spacer().frame(width: 12)
            }
            Image(systemName: icon.symbol)
                .scaledFont(.system(size: 11))
                .foregroundStyle(selected ? Color.white : icon.color)
                .frame(width: 14)
            Text(highlighted(info.name, info.nameRanges, bold: true))
                .scaledFont(.system(size: 12.5))
                .lineLimit(1)
                .layoutPriority(1)
            Text(highlighted(info.folder, info.folderRanges, bold: false))
                .scaledFont(.system(size: 11.5))
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 8)
            if let mark {
                LineCounts(added: mark.added, deleted: mark.deleted, onAccent: selected)
                Text(mark.kind.rawValue)
                    .scaledFont(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(selected ? Color.white : GitColors.color(for: mark.kind))
                    .help(mark.kind.name)
            }
            if let count = info.hitCount {
                Text(count)
                    .scaledFont(.system(size: 10.5))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(selected ? Color.white.opacity(0.22) : Color.primary.opacity(0.1)))
                    .help("Lines matching in this file")
            }
        }
    }

    private func highlighted(_ text: String, _ ranges: [Range<Int>], bold: Bool) -> AttributedString {
        var out = AttributedString()
        var offset = 0
        var rest = Substring(text)
        for range in ranges where range.lowerBound >= offset && range.upperBound <= text.count {
            out += AttributedString(rest.prefix(range.lowerBound - offset))
            rest = rest.dropFirst(range.lowerBound - offset)
            var hit = AttributedString(rest.prefix(range.count))
            hit.foregroundColor = selected ? .white : appearancePair(0xf0c773, 0x9a6a00)
            if bold { hit.inlinePresentationIntent = .stronglyEmphasized }
            hit.underlineStyle = selected ? .single : nil
            out += hit
            rest = rest.dropFirst(range.count)
            offset = range.upperBound
        }
        out += AttributedString(rest)
        return out
    }
}

/// A matching line: number, then the text with the match marked.
private struct LineResultRow: View {
    let hit: ContentHit
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("\(hit.line)")
                .scaledFont(.system(size: 11, design: .monospaced))
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                .frame(width: 44, alignment: .trailing)
            Text(snippet)
                .scaledFont(.system(size: 12, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, 26)
    }

    private var snippet: AttributedString {
        var match = AttributedString(hit.match)
        match.backgroundColor = appearancePair(0xe6bf7a, 0xf2c14e).opacity(selected ? 0.45 : 0.28)
        match.foregroundColor = selected ? .white : appearancePair(0xf5d69e, 0x7a5200)
        return AttributedString(hit.before) + match + AttributedString(hit.after)
    }
}
