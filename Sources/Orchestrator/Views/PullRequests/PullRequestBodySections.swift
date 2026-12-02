import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// The PR body split at its `## ` headings (the repo's PR template).
struct PullRequestBodySection: Identifiable, Hashable {
    var id: String { title }
    let title: String
    let markdown: String

    /// Summary and Risk open by default; the rest collapsed.
    var expandedByDefault: Bool {
        let t = title.lowercased()
        return t.hasPrefix("summary") || t.hasPrefix("risk") || title.isEmpty
    }

    static func parse(_ body: String) -> [PullRequestBodySection] {
        var sections: [PullRequestBodySection] = []
        var title = ""
        var lines: [String] = []
        func flush() {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty || !title.isEmpty {
                sections.append(PullRequestBodySection(title: title, markdown: text))
            }
            lines = []
        }
        for raw in body.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") || line.hasPrefix("# ") {
                flush()
                title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            } else {
                lines.append(raw)
            }
        }
        flush()
        return sections
    }
}

/// Board 1's "From the PR body": each template section as a disclosure,
/// Summary and Risk expanded. Markdown is rendered inline per paragraph
/// with Foundation's parser — a web view can't size itself in a list.
struct PullRequestBodySections: View {
    let markdownBody: String
    @State private var collapsed: Set<String> = []
    @State private var seeded = false

    private var sections: [PullRequestBodySection] { PullRequestBodySection.parse(markdownBody) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            SectionLabel("From the PR body")
            if sections.isEmpty {
                Text("No description.")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            } else {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                    ForEach(sections) { section in
                        sectionView(section)
                    }
                }
                .padding(AppShellTokens.paddingL)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
        }
        .onAppear(perform: seedCollapsed)
        .onChange(of: markdownBody) { _, _ in seeded = false; seedCollapsed() }
    }

    /// Collapsed state starts from the template defaults, in an event
    /// path rather than `body`.
    private func seedCollapsed() {
        guard !seeded else { return }
        seeded = true
        collapsed = Set(sections.filter { !$0.expandedByDefault }.map(\.id))
    }

    @ViewBuilder
    private func sectionView(_ section: PullRequestBodySection) -> some View {
        let open = !collapsed.contains(section.id)
        VStack(alignment: .leading, spacing: 4) {
            if !section.title.isEmpty {
                Button {
                    if open { collapsed.insert(section.id) } else { collapsed.remove(section.id) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .scaledFont(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 10)
                        Text(section.title)
                            .scaledFont(.system(size: 12, weight: .semibold))
                        if !open {
                            Text(firstLine(section.markdown))
                                .scaledFont(.system(size: 11))
                                .foregroundStyle(AppShellTokens.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if open {
                MarkdownParagraphs(markdown: section.markdown)
                    .padding(.leading, section.title.isEmpty ? 0 : 15)
            }
        }
    }

    private func firstLine(_ text: String) -> String {
        text.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
    }
}

/// Paragraph-by-paragraph inline Markdown (bold, code, links); list
/// items keep their bullet. Enough for a PR description in a side pane.
struct MarkdownParagraphs: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                Text(attributed(block))
                    .scaledFont(.system(size: 12))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var blocks: [String] {
        var out: [String] = []
        var current: [String] = []
        for line in markdown.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                if !current.isEmpty { out.append(current.joined(separator: " ")); current = [] }
            } else if t.hasPrefix("- ") || t.hasPrefix("* ") || t.first?.isNumber == true && t.contains(". ") {
                if !current.isEmpty { out.append(current.joined(separator: " ")); current = [] }
                out.append(t)
            } else {
                current.append(t)
            }
        }
        if !current.isEmpty { out.append(current.joined(separator: " ")) }
        return out
    }

    private func attributed(_ block: String) -> AttributedString {
        var text = block
        if text.hasPrefix("- ") || text.hasPrefix("* ") { text = "•  " + text.dropFirst(2) }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

#Preview("Body sections") {
    PullRequestBodySections(markdownBody: PullRequestsMockData.body)
        .padding()
        .frame(width: 400)
        .background(AppShellTokens.panelBackground, in: Rectangle())
}
