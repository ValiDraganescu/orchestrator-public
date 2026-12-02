import SwiftUI
import OrchestratorCore
import OrchestratorSyntax
import OrchestratorUI

/// The file viewer's JSON preview: the document as a collapsible tree
/// (`JSONTreeView`). It parses off the main actor, again 150ms after typing
/// pauses. While the text doesn't parse, the last good tree stays under a
/// strip naming the error (or an error screen when there's no good tree
/// yet); either offers the error's line in the editor. Double-clicking a
/// value shows it in the editor (`showLine`).
struct JSONPreview: View {
    let text: String
    var find: FindSession?
    @Binding var info: String?
    let showLine: (Int) -> Void
    /// The open file's undo stack, for ⌘Z in the tree (Format).
    var undoManager: UndoManager?

    @State private var root: JSONNode?
    @State private var error: JSONParseError?
    @State private var parsed = false
    @Environment(\.textScale) private var textScale

    var body: some View {
        VStack(spacing: 0) {
            if let error, root != nil {
                errorStrip(error)
                Divider()
            }
            if let root {
                JSONTreeView(root: root, fontSize: 12.5 * textScale, find: find, onOpenLine: showLine, undoManager: undoManager)
            } else if let error {
                VStack(spacing: AppShellTokens.paddingM) {
                    Image(systemName: "curlybraces")
                        .scaledFont(.system(size: 30, weight: .light))
                        .foregroundStyle(Color.secondary.opacity(0.5))
                    Text("Not valid JSON")
                        .scaledFont(.system(size: 13, weight: .semibold))
                    Text(error.description)
                        .scaledFont(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .multilineTextAlignment(.center)
                    Button("Show in Editor") { showLine(error.line) }
                        .controlSize(.small)
                }
                .padding(AppShellTokens.paddingXXL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if parsed {
                EmptyState(icon: "curlybraces", iconSize: 32, iconColor: Color.secondary.opacity(0.5), title: "Empty file")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: text.hashValue) { await parse() }
    }

    private func errorStrip(_ error: JSONParseError) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Image(systemName: "exclamationmark.triangle.fill")
                .scaledFont(.system(size: 11))
                .foregroundStyle(.orange)
            Text(error.description)
                .scaledFont(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            Button("Show in Editor") { showLine(error.line) }
                .controlSize(.small)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingXS)
        .background(Color.orange.opacity(0.12), in: Rectangle())
    }

    private func parse() async {
        if parsed { try? await Task.sleep(nanoseconds: 150_000_000) }
        guard !Task.isCancelled else { return }
        let text = text
        let result: Result<JSONDocument, JSONParseError>? = await Task.detached(priority: .userInitiated) {
            if text.allSatisfy(\.isWhitespace) { return nil }
            do { return .success(try JSONDocument.parse(text)) } catch let error as JSONParseError { return .failure(error) } catch {
                return .failure(JSONParseError(message: "\(error)", line: 1, column: 1))
            }
        }.value
        guard !Task.isCancelled else { return }
        parsed = true
        switch result {
        case .success(let document):
            root = document.root
            error = nil
            info = [Self.summary(document.root), document.hasComments ? "with comments" : nil, MediaPreview.byteSize(text.utf8.count)]
                .compactMap { $0 }.joined(separator: " · ")
        case .failure(let failure):
            error = failure
            info = "invalid · " + MediaPreview.byteSize(text.utf8.count)
        case nil:
            root = nil
            error = nil
            info = nil
        }
    }

    /// "object · 12 keys", "array · 3 items", "string".
    static func summary(_ node: JSONNode) -> String {
        let count = node.children.count
        switch node.kind {
        case .object: return "object · \(count) \(count == 1 ? "key" : "keys")"
        case .array: return "array · \(count) \(count == 1 ? "item" : "items")"
        case .string: return "string"
        case .number: return "number"
        case .bool: return "boolean"
        case .null: return "null"
        }
    }
}
