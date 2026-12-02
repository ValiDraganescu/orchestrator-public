import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Right-click ▸ New File… / New Folder… in the file tree, for one folder.
struct NewItemMenuItems: View {
    let model: FileTreeModel
    let folder: String

    var body: some View {
        Button("New File…") { model.newItem = NewItemRequest(kind: .file, folder: folder) }
        Button("New Folder…") { model.newItem = NewItemRequest(kind: .folder, folder: folder) }
    }
}

/// Asks the name for a New File… / New Folder… (`a/b/c.swift` makes the
/// folders on the way). The problem with the typed name shows as it's
/// typed (`FileCreate.problem`); Create, or Return, makes it.
struct NewItemSheet: View {
    let request: NewItemRequest
    let root: String
    let create: (String) throws -> Void
    let onDone: () -> Void

    @State private var name = ""
    @State private var failure: String?
    @FocusState private var focused: Bool

    private var title: String { request.kind == .file ? "New File" : "New Folder" }

    /// Where it goes, relative to the checkout.
    private var place: String {
        let relative = FileComparison.relative(request.folder, root: root)
        return relative == request.folder ? "the checkout's root" : relative + "/"
    }

    private var problem: String? {
        name.isEmpty ? nil : FileCreate.problem(name: name, in: request.folder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .scaledFont(.system(size: 15, weight: .semibold))
            Text("In \(place)")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .lineLimit(1)
                .truncationMode(.middle)
            TextField(request.kind == .file ? "name.ext or folder/name.ext" : "name or folder/name", text: $name)
                .textFieldStyle(.roundedBorder)
                .scaledFont(.system(size: 12, design: .monospaced))
                .focused($focused)
                .onSubmit(submit)
                .onChange(of: name) { _, _ in failure = nil }
            if let message = failure ?? problem {
                Text(message)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || problem != nil)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { focused = true }
    }

    private func submit() {
        guard problem == nil, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            try create(name)
            onDone()
        } catch {
            failure = error.localizedDescription
        }
    }
}
