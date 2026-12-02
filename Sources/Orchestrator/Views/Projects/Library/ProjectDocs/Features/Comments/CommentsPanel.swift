import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The feature's comments: what each points at, the replies, and Reply / Resolve / Reopen / Delete.
/// Clicking what a comment points at shows it on its page.
struct CommentsPanel: View {
    @ObservedObject var model: FeaturesModel
    /// The panel has taken the page's place (a narrow pane): picking a comment closes it to show the page.
    var showsPageOnPick = false

    var body: some View {
        let open = model.openComments
        let resolved = model.resolvedComments
        VStack(spacing: 0) {
            HStack(spacing: AppShellTokens.paddingS) {
                Text("Comments").scaledFont(.system(size: 12, weight: .semibold))
                Text("\(open.count) open").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                Spacer(minLength: 0)
                Button { model.navigation.showsComments = false } label: {
                    Image(systemName: "xmark").scaledFont(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .help("Close the comments")
                .accessibilityLabel("Close the comments")
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingM)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                        if open.isEmpty {
                            Text("No open comments. Turn on Comment, then click anything on the page.")
                                .scaledFont(.system(size: 11))
                                .foregroundStyle(AppShellTokens.secondaryInk)
                                .padding(.vertical, AppShellTokens.paddingS)
                        }
                        ForEach(open) { CommentCard(comment: $0, model: model, showsPageOnPick: showsPageOnPick).id($0.id) }
                        if !resolved.isEmpty {
                            Button("\(model.navigation.showsResolvedComments ? "Hide" : "Show") \(resolved.count) resolved") {
                                model.navigation.showsResolvedComments.toggle()
                            }
                            .buttonStyle(.link)
                            .scaledFont(.system(size: 11))
                            if model.navigation.showsResolvedComments {
                                ForEach(resolved) { CommentCard(comment: $0, model: model, showsPageOnPick: showsPageOnPick).id($0.id) }
                            }
                        }
                    }
                    .padding(AppShellTokens.paddingL)
                }
                .onChange(of: model.panelFocus) { _, id in
                    guard let id else { return }
                    scroll.scrollTo(id, anchor: .top)
                    model.clearPanelFocus()
                }
            }
        }
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }
}

private struct CommentCard: View {
    let comment: DocComment
    @ObservedObject var model: FeaturesModel
    let showsPageOnPick: Bool
    @FocusState private var replyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Button {
                model.show(comment)
                if showsPageOnPick { model.navigation.showsComments = false }
            } label: {
                Text("\(comment.id) · \(comment.anchor.summary)")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show it on the page")
            message(author: comment.isFromOperator ? "You" : comment.author, date: comment.date, body: comment.body, fromAgent: !comment.isFromOperator)
            ForEach(Array(comment.replies.enumerated()), id: \.offset) { _, reply in
                message(author: reply.isFromOperator ? "You" : reply.author, date: reply.date, body: reply.body, fromAgent: !reply.isFromOperator)
            }
            if comment.isWaitingForAgent {
                Label("Waiting for the agent's answer", systemImage: "clock")
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(Color.orange)
            }
            if model.replyingTo == comment.id { replyField } else { actions }
        }
        .padding(AppShellTokens.paddingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(comment.isOpen ? 0.05 : 0.025), in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
        .opacity(comment.isOpen ? 1 : 0.75)
    }

    private func message(author: String, date: Date?, body: String, fromAgent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: AppShellTokens.paddingXS) {
                Text(author)
                    .scaledFont(.system(size: 11, weight: .semibold))
                    .foregroundStyle(fromAgent ? Color.accentColor : Color.primary)
                if let date {
                    Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                }
            }
            Text(body)
                .scaledFont(.system(size: 12))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, fromAgent ? AppShellTokens.paddingM : 0)
        .overlay(alignment: .leading) {
            if fromAgent { Rectangle().fill(Color.accentColor.opacity(0.5)).frame(width: 2) }
        }
    }

    private var actions: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            Button("Reply") {
                model.replyText = ""
                model.replyingTo = comment.id
                replyFocused = true
            }
            if comment.isOpen {
                Button("Resolve") { Task { await model.resolve(comment.id) } }
            } else {
                Button("Reopen") { Task { await model.reopen(comment.id) } }
            }
            Spacer(minLength: 0)
            Button("Delete") { model.pendingDelete = comment }
                .foregroundStyle(Color.red)
        }
        .buttonStyle(.plain)
        .scaledFont(.system(size: 11, weight: .medium))
        .foregroundStyle(AppShellTokens.secondaryInk)
    }

    private var replyField: some View {
        VStack(alignment: .trailing, spacing: AppShellTokens.paddingS) {
            TextField("Reply", text: $model.replyText, axis: .vertical)
                .textFieldStyle(.plain)
                .scaledFont(.system(size: 12))
                .lineLimit(2...8)
                .focused($replyFocused)
                .padding(AppShellTokens.paddingS)
                .background(AppShellTokens.contentBackground, in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous).stroke(AppShellTokens.cardStroke))
                .onAppear { replyFocused = true }
            HStack(spacing: AppShellTokens.paddingS) {
                Text("⌘↵ to send").scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk)
                Spacer(minLength: 0)
                Button("Cancel") { model.replyingTo = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Send") { Task { await model.reply(to: comment.id, text: model.replyText) } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .controlSize(.small)
        }
    }
}
