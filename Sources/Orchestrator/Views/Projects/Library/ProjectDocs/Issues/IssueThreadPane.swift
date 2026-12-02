import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The picked row's thread from `resolved-issues.md`: what the row says (state, where it came
/// from, done when) over the thread rendered as Markdown, so its screenshots and inline SVG show.
struct IssueThreadPane: View {
    let id: String
    /// The row, when `tasks.md` or `tasks-archive.md` has one with this id.
    let row: IssueRow?
    let isArchived: Bool
    let thread: IssueThread?
    /// The `orc-docs` URL of `resolved-issues.md`: what the thread's relative links resolve against.
    let pageURL: URL?
    let file: URL
    let revision: Int
    let onOpen: (DocsLink) -> Void
    /// A link to another thread of the file (`#other-id`).
    let onPick: (String) -> Void
    let close: () -> Void

    /// Hands a click on a link to another thread (`#id`, `resolved-issues.md#id`) to the app.
    static let threadLinks = DocsUserScript(id: "issue-thread-links", source: """
    document.addEventListener('click', function (event) {
      var link = event.target.closest ? event.target.closest('a[href]') : null;
      if (!link) { return; }
      var match = /^(?:\\.\\/)?(?:resolved-issues\\.md)?#(.+)$/.exec(link.getAttribute('href') || '');
      if (!match) { return; }
      event.preventDefault();
      var id = match[1];
      try { id = decodeURIComponent(id); } catch (e) {}
      window.webkit.messageHandlers.orcDocs.postMessage({ type: 'issue', id: id });
    }, true);
    """)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let thread, let pageURL {
                DocsMarkdownView(markdown: thread.markdown, base: pageURL, revision: revision, stripsFrontMatter: false,
                                 userScripts: [Self.threadLinks], onOpen: onOpen) { message in
                    if message.type == "issue", let id = message.dictionary?["id"] as? String { onPick(id) }
                }
                .id(thread.id)
            } else {
                DocsHint(text: "No thread \(id) in \(IssueTracker.threadsFile).")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingM) {
                Text(id)
                    .scaledFont(.system(size: 12, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .layoutPriority(-1)
                if let row {
                    if !row.severity.isEmpty {
                        Chip(label: row.severity, color: IssuesStyle.color(severity: row.severity)).fixedSize()
                    }
                    IssueStateLabel(state: row.state).fixedSize()
                    if isArchived {
                        Text("archived")
                            .scaledFont(.system(size: 10))
                            .foregroundStyle(AppShellTokens.tertiaryInk)
                            .fixedSize()
                    }
                }
                Spacer(minLength: AppShellTokens.paddingS)
                DocsOpenFileButton(file: file, title: IssueTracker.threadsFile).fixedSize()
                IconButton(symbol: "xmark", help: "Close the thread", size: 10, weight: .semibold, action: close)
            }
            if let row {
                fact("From", row.needs)
                fact("Worker", row.worker == "—" ? "" : row.worker)
                fact("Done when", row.doneWhen)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    @ViewBuilder
    private func fact(_ name: String, _ value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                Text(name)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .frame(width: 66, alignment: .leading)
                Text(value)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
