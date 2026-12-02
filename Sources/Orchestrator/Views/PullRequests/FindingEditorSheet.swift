import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// New / edit finding by hand: severity, title, `path` + `line`, the
/// inline comment, optional evidence. Hoisted on `PullRequestsScreen`
/// (`PullRequestsUIState.findingEditor`). Saves through the store; a
/// throw stays in the sheet as a message.
struct FindingEditorSheet: View {
    @EnvironmentObject private var store: PullRequestStore
    let target: FindingEditorTarget
    let changedPaths: [String]
    let onDone: () -> Void

    @State private var severity: FindingSeverity = .shouldFix
    @State private var title = ""
    @State private var path = ""
    @State private var line = ""
    @State private var comment = ""
    @State private var evidence = ""
    @State private var error: String?

    private var isEdit: Bool { target.existing != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text(isEdit ? "Edit finding" : "New finding")
                .scaledFont(.system(size: 15, weight: .semibold))
            Form {
                Picker("Severity", selection: $severity) {
                    ForEach(FindingSeverity.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField("Title", text: $title, prompt: Text("One line, as the review will show it"))
                HStack {
                    TextField("Path", text: $path, prompt: Text("repo-relative; empty = about the PR itself"))
                    if !changedPaths.isEmpty {
                        Menu {
                            ForEach(changedPaths, id: \.self) { p in
                                Button(p) { path = p }
                            }
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Pick a changed file")
                    }
                }
                TextField("Line", text: $line, prompt: Text("line in the PR head's version"))
                    .frame(maxWidth: 200)
                TextField("Comment", text: $comment, prompt: Text("The inline comment as GitHub will show it"), axis: .vertical)
                    .lineLimit(4...10)
                TextField("Evidence", text: $evidence, prompt: Text("optional: what you saw"), axis: .vertical)
                    .lineLimit(2...6)
            }
            .formStyle(.grouped)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(GitColors.modified)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onDone).keyboardShortcut(.cancelAction)
                Button(isEdit ? "Save" : "Add finding", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || comment.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 560)
        .onAppear(perform: seed)
    }

    private func seed() {
        if let f = target.existing {
            severity = f.severity
            title = f.title
            path = f.path ?? ""
            line = f.line.map(String.init) ?? ""
            comment = f.editedBody ?? f.body
            evidence = f.evidence ?? ""
        } else {
            path = target.path ?? ""
            line = target.line.map(String.init) ?? ""
            evidence = target.quotedLines ?? ""
        }
    }

    private func save() {
        let cleanPath = path.trimmingCharacters(in: .whitespaces)
        let cleanLine = Int(line.trimmingCharacters(in: .whitespaces))
        let cleanEvidence = evidence.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let existing = target.existing {
                _ = try store.updateFinding(
                    id: existing.id, severity: severity, title: title,
                    path: .some(cleanPath.isEmpty ? nil : cleanPath), line: .some(cleanLine),
                    // The operator's text is the edit, the reviewer's body stays.
                    body: existing.origin == .byOperator ? comment : nil,
                    editedBody: existing.origin == .byOperator ? nil : .some(comment == existing.body ? nil : comment),
                    evidence: .some(cleanEvidence.isEmpty ? nil : cleanEvidence))
            } else {
                guard let review = store.review(id: target.reviewID) else { throw PullRequestError.reviewNotFound }
                try store.addFinding(
                    review: review, severity: severity, title: title,
                    path: cleanPath.isEmpty ? nil : cleanPath, line: cleanLine,
                    body: comment, evidence: cleanEvidence.isEmpty ? nil : cleanEvidence, origin: .byOperator)
            }
            onDone()
        } catch {
            self.error = ReviewWorkspaceModel.describe(error)
        }
    }
}

#Preview("New finding from a selection") {
    FindingEditorSheet(
        target: FindingEditorTarget(reviewID: PullRequestsMockData.reviewID, path: "src/vouchers/webhooks/giftbox.ts", line: 86,
                                    quotedLines: "> if (event.type === \"voucher.refunded\") {\n>   try {"),
        changedPaths: PullRequestsMockData.files.map(\.path),
        onDone: {})
    .environmentObject(PullRequestsMockData.emptyStore())
}
