import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// Over a ready page, after a migration: what the code still says about the old docs
/// folder. Report only; the scan runs in `ProjectDocsStore`, off main.
struct ProjectDocsLeftoversNotice: View {
    @ObservedObject var project: RootProject
    @ObservedObject var store: ProjectDocsStore

    var body: some View {
        if let leftovers = store.leftovers[project.id] {
            DocsLeftoversView(
                leftovers: leftovers,
                defaultBranch: ProjectDocsText.defaultBranch(project),
                scanning: store.scanningLeftovers.contains(project.id),
                onRescan: { Task { await store.rescanLeftovers(DocsProject(project)) } },
                onDismiss: { store.dismissLeftovers(project.id) })
        }
    }
}

struct DocsLeftoversView: View {
    let leftovers: DocsLeftovers
    var defaultBranch = "main"
    var scanning = false
    /// How many paths of each kind are listed; the rest is a count (Copy list has all).
    var shown = 6
    var onRescan: () -> Void = {}
    var onDismiss: () -> Void = {}
    /// The full lists are folded away until asked for: the notice sits over the page.
    @State var expanded = false

    var body: some View {
        let legacy = leftovers.legacyFolder
        HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
            Image(systemName: leftovers.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                .scaledFont(.system(size: 13, weight: .medium))
                .foregroundStyle(leftovers.isEmpty ? AppShellTokens.successDot : AppShellTokens.warningDot)
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                if leftovers.isEmpty {
                    Text("Nothing tracked on \(defaultBranch) still points at \(legacy)/features, \(legacy)/knowledge or \(legacy)/issues.")
                        .scaledFont(.system(size: 12))
                } else {
                    Text("Left behind on \(defaultBranch): the code still points at \(legacy)/. Nothing was edited; fix these in a code branch (docs_info lists them for an agent).")
                        .scaledFont(.system(size: 12, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if !leftovers.readers.isEmpty {
                        group("Read a file that is gone (\(leftovers.readers.count)); these fail at run or test time. A best guess from the line's text, not a parse:",
                              leftovers.readers.map { "\($0.path):\($0.readingLines.map(String.init).joined(separator: ","))" })
                    }
                    let others = leftovers.mentions.filter { !$0.readsFile }
                    if expanded {
                        if !leftovers.imports.isEmpty {
                            group("Import the old index (remove the line @\(legacy)/knowledge/INDEX.md; the app puts the index in every agent's prompt):", leftovers.imports)
                        }
                        if let skill = leftovers.supervisorSkill {
                            group("The project's own supervisor skill, replaced by the bundled orc-supervisor and the Features tool window:",
                                  ["\(skill.path)/ (\(skill.trackedFiles) tracked file\(skill.trackedFiles == 1 ? "" : "s"))"]
                                    + leftovers.skillMentions.map { "named in \($0.path):\($0.lines.prefix(4).map(String.init).joined(separator: ","))" })
                        } else if !leftovers.skillMentions.isEmpty {
                            group("Name the old supervisor skill:", leftovers.skillMentions.map(\.path))
                        }
                        if !others.isEmpty {
                            group("Mention \(legacy)/features, \(legacy)/knowledge or \(legacy)/issues (\(others.count) file\(others.count == 1 ? "" : "s"); comments and links, mostly):",
                                  others.map(\.path))
                        }
                    } else {
                        let rest = Self.summary(leftovers, others: others.count)
                        if !rest.isEmpty {
                            Text("Also: " + rest.joined(separator: " · "))
                                .scaledFont(.system(size: 11))
                                .foregroundStyle(AppShellTokens.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack(spacing: AppShellTokens.paddingM) {
                    Text("Read from \(leftovers.scanned).")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    if !leftovers.isEmpty, !Self.summary(leftovers, others: leftovers.mentions.filter { !$0.readsFile }.count).isEmpty {
                        Button(expanded ? "Hide files" : "Show files") { expanded.toggle() }
                    }
                    Button("Check again", action: onRescan).disabled(scanning)
                    if !leftovers.isEmpty {
                        Button("Copy list") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Self.listing(leftovers), forType: .string)
                        }
                    }
                    if scanning { ProgressView().controlSize(.small) }
                }
                .controlSize(.small)
            }
            Spacer(minLength: AppShellTokens.paddingM)
            Button(action: onDismiss) {
                Image(systemName: "xmark").scaledFont(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppShellTokens.secondaryInk)
            .help("Dismiss until the next Check again")
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((leftovers.isEmpty ? AppShellTokens.successDot : AppShellTokens.warningDot).opacity(0.10), in: Rectangle())
    }

    private func group(_ title: String, _ paths: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(paths.prefix(shown).enumerated()), id: \.offset) { _, path in
                Text(path)
                    .scaledFont(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if paths.count > shown {
                Text("and \(paths.count - shown) more (Copy list has them all)")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
    }

    /// What the folded notice says about everything but the files that read a docs file.
    static func summary(_ leftovers: DocsLeftovers, others: Int) -> [String] {
        var parts: [String] = []
        if !leftovers.imports.isEmpty {
            parts.append("\(leftovers.imports.joined(separator: ", ")) imports @\(leftovers.legacyFolder)/knowledge/INDEX.md")
        }
        if let skill = leftovers.supervisorSkill {
            var part = "the old skill \(skill.path)/ (\(skill.trackedFiles) file\(skill.trackedFiles == 1 ? "" : "s"))"
            if !leftovers.skillMentions.isEmpty { part += ", named in \(leftovers.skillMentions.map(\.path).joined(separator: ", "))" }
            parts.append(part)
        } else if !leftovers.skillMentions.isEmpty {
            parts.append("the old supervisor skill is named in \(leftovers.skillMentions.map(\.path).joined(separator: ", "))")
        }
        if others > 0 { parts.append("\(others) other file\(others == 1 ? "" : "s") mention \(leftovers.legacyFolder)/ (comments and links, mostly)") }
        return parts
    }

    /// Every path, as text for the pasteboard.
    static func listing(_ leftovers: DocsLeftovers) -> String {
        var lines: [String] = []
        if !leftovers.readers.isEmpty {
            lines.append("# Read a file under \(leftovers.legacyFolder)/ (best guess)")
            lines += leftovers.readers.map { "\($0.path):\($0.readingLines.map(String.init).joined(separator: ","))" }
        }
        if !leftovers.imports.isEmpty {
            lines.append("# Import @\(leftovers.legacyFolder)/knowledge/INDEX.md")
            lines += leftovers.imports
        }
        if let skill = leftovers.supervisorSkill { lines += ["# The old supervisor skill", "\(skill.path)/"] }
        if !leftovers.skillMentions.isEmpty {
            lines.append("# Name the old supervisor skill")
            lines += leftovers.skillMentions.map(\.path)
        }
        let others = leftovers.mentions.filter { !$0.readsFile }
        if !others.isEmpty {
            lines.append("# Mention \(leftovers.legacyFolder)/features, /knowledge or /issues")
            lines += others.map(\.path)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
