import AppKit
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// An entry point (`Manager`, with where it is served) or a group inside one: a click folds it.
struct ProjectTreeGroupRow: View {
    let row: ProjectTreeListing.GroupRow
    /// A filter is on: the count reads "3 of 12".
    let isFiltered: Bool
    let toggle: () -> Void

    private var isEntry: Bool { row.depth == 0 }

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingS) {
                Image(systemName: row.isOpen ? "chevron.down" : "chevron.right")
                    .scaledFont(.system(size: 8, weight: .bold))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .frame(width: 10)
                Text(row.name)
                    .scaledFont(.system(size: isEntry ? 12.5 : 11.5, weight: .semibold))
                    .foregroundStyle(isEntry ? Color.primary : AppShellTokens.secondaryInk)
                    .lineLimit(1)
                    .layoutPriority(1)
                if !row.host.isEmpty {
                    Text(row.host)
                        .scaledFont(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: AppShellTokens.paddingS)
                Text(isFiltered ? "\(row.shown) of \(row.total)" : "\(row.total)")
                    .scaledFont(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(AppShellTokens.tertiaryInk)
            }
            .padding(.leading, AppShellTokens.paddingM + CGFloat(row.depth) * ProjectTreePageRow.indent)
            .padding(.trailing, AppShellTokens.paddingL)
            .padding(.vertical, isEntry ? AppShellTokens.paddingS : AppShellTokens.paddingXS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isEntry ? Color.primary.opacity(0.05) : Color.clear,
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, isEntry ? AppShellTokens.paddingM : 0)
        .help(row.isOpen ? "Fold \(row.name)" : "Show the \(row.total) page\(row.total == 1 ? "" : "s") of \(row.name)")
    }
}

/// One page: its path, the features that mention it, its source file and Open. A click on the
/// row picks it, which spells out the source path and every feature under it.
struct ProjectTreePageRow: View {
    static let indent: CGFloat = 14

    let row: ProjectTreeListing.PageRow
    let isPicked: Bool
    /// The list's width: a narrow pane shows fewer chips and no source file name beside Open.
    let width: CGFloat
    let pick: () -> Void
    let openFeature: (ProjectTreeFeature) -> Void
    /// The source file in the main checkout; nil when the module names none.
    let source: URL?
    let openSource: (URL) -> Void
    @State private var hovering = false

    private var page: ProjectTreeRoute { row.page }
    private var compact: Bool { width < 700 }
    private var chipLimit: Int { width < 700 ? 2 : (width < 1000 ? 3 : 4) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingM) {
                ProjectTreePath(path: page.path)
                    .layoutPriority(2)
                HStack(spacing: AppShellTokens.paddingXS) {
                    ForEach(page.features.prefix(chipLimit)) { feature in
                        ProjectTreeFeatureChip(feature: feature) { openFeature(feature) }
                    }
                    if page.features.count > chipLimit {
                        Text("+\(page.features.count - chipLimit)")
                            .scaledFont(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .help(page.features.dropFirst(chipLimit).map(\.id).joined(separator: ", "))
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                if let file = page.file, !compact {
                    Text(Self.tail(file))
                        .scaledFont(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                        .fixedSize()
                        .layoutPriority(1)
                        .help(file)
                }
                if let source {
                    Button { openSource(source) } label: {
                        Image(systemName: "arrow.up.forward.square")
                            .scaledFont(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(hovering || isPicked ? Color.accentColor : AppShellTokens.tertiaryInk)
                    .help("Open \(page.file ?? source.lastPathComponent)")
                }
            }
            if isPicked { detail }
        }
        .padding(.leading, AppShellTokens.paddingM + CGFloat(row.depth) * Self.indent + 16)
        .padding(.trailing, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingXS + 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isPicked ? Color.accentColor.opacity(0.12) : (hovering ? Color.primary.opacity(0.04) : Color.clear),
                    in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: pick)
        .onHover { hovering = $0 }
        .contextMenu {
            if let source {
                Button("Open Source File") { openSource(source) }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([source]) }
                Button("Copy Source Path") { Self.copy(source.path) }
            }
            Button("Copy Page Path") { Self.copy(page.path) }
        }
    }

    /// The picked row: the whole source path, and each feature by its title.
    private var detail: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            if let file = page.file {
                HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                    label("Source")
                    Text(file)
                        .scaledFont(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                label("Features")
                if page.features.isEmpty {
                    Text(page.path == "/" ? "The entry point's own page is not matched against the docs." : "No feature's docs mention \(page.path).")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(page.features) { feature in
                            Button { openFeature(feature) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingS) {
                                    Text(feature.title)
                                        .scaledFont(.system(size: 11.5, weight: .medium))
                                        .lineLimit(1)
                                    Text(feature.id)
                                        .scaledFont(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(AppShellTokens.tertiaryInk)
                                        .lineLimit(1)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Open \(feature.title) in the Features tool window")
                        }
                    }
                }
            }
        }
        .padding(.bottom, AppShellTokens.paddingXS)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(AppShellTokens.tertiaryInk)
            .frame(width: 56, alignment: .leading)
    }

    /// `ProjectManager/src/app/(app)/sites/page.tsx` → `sites/page.tsx`, as the web app showed it.
    static func tail(_ file: String) -> String {
        file.split(separator: "/").suffix(2).joined(separator: "/")
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A route, with its dynamic segments (`[id]`, `[[...slug]]`, `:id`) set apart.
private struct ProjectTreePath: View {
    let path: String

    var body: some View {
        text
            .scaledFont(.system(size: 12, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
            .help(path)
    }

    private var text: Text {
        let segments = path.split(separator: "/")
        guard !segments.isEmpty else { return Text("/") }
        return segments.reduce(Text("")) { line, segment in
            let dynamic = segment.hasPrefix("[") || segment.hasPrefix(":")
            return line + Text("/").foregroundStyle(AppShellTokens.tertiaryInk)
                + Text(String(segment)).foregroundStyle(dynamic ? Color.purple.asText : Color.primary)
        }
    }
}

/// A feature whose docs mention the page: a click opens it in the Features tool window.
private struct ProjectTreeFeatureChip: View {
    let feature: ProjectTreeFeature
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Text(feature.id)
                .scaledFont(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(Color.accentColor.asText)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Mentioned in \(feature.title)")
    }
}
