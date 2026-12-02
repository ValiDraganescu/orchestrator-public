import Combine
import Foundation
import OrchestratorSyntax

/// Code intelligence for one worktree (or any checkout): its symbol index,
/// the language servers its open files need, and the documents open in
/// its editors, kept in sync with those servers. Every worktree gets its
/// own, so two worktrees of one project never share a server, an index or
/// a document (`CodeWorkspaces`).
@MainActor
public final class CodeWorkspace: ObservableObject, EditorIntelligence {
    public let root: String
    public let index: SymbolIndex
    /// The servers started for this worktree, in the order they started.
    @Published public private(set) var servers: [LanguageServer] = []
    /// When a view or an editor last used it (`CodeWorkspaces` puts idle
    /// ones away).
    private(set) var lastUsed = Date()

    private var documents: [String: OpenDocument] = [:]
    private var serverByID: [String: LanguageServer] = [:]
    private var watches: [AnyCancellable] = []
    /// The raw LSP items of the last answers, for `completionItem/resolve`.
    private var rawItems: [Int: (server: LanguageServer, item: JSON)] = [:]
    private var nextItemID = 1

    final class OpenDocument {
        let path: String
        let language: SyntaxLanguage?
        let languageID: String
        var version = 1
        var text: NSMutableString
        var lines: LineIndex
        var editors = 1

        init(path: String, language: SyntaxLanguage?, text: String) {
            self.path = path
            self.language = language
            self.languageID = language.map { ServerSpec.languageID(path: path, language: $0) } ?? "plaintext"
            self.text = NSMutableString(string: text)
            self.lines = LineIndex(self.text)
        }

        var uri: String { LSP.uri(path) }
    }

    init(root: String) {
        self.root = root
        self.index = SymbolIndex(root: root)
        watches.append(index.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        index.onFilesChanged = { [weak self] changes in self?.forward(changes) }
    }

    /// A view shows this worktree, or an editor uses it: index it.
    public func activate() {
        lastUsed = Date()
        index.start()
    }

    /// Stops its servers (the index stays).
    func putServersAway() {
        for server in servers { server.stop() }
        servers.removeAll()
        serverByID.removeAll()
    }

    func shutDown() {
        putServersAway()
        index.stop()
    }

    var hasOpenDocuments: Bool { !documents.isEmpty }

    // MARK: Servers

    private func server(for language: SyntaxLanguage?) -> LanguageServer? {
        guard let language, let spec = ServerCatalog.spec(for: language) else { return nil }
        if let server = serverByID[spec.id] {
            server.start()
            return server
        }
        let server = LanguageServer(spec: spec, root: root)
        server.onReady = { [weak self, weak server] in
            guard let self, let server else { return }
            for document in self.documents.values where ServerCatalog.spec(for: document.language ?? .markdown)?.id == server.id {
                self.sendOpen(document, to: server)
            }
        }
        watches.append(server.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        serverByID[spec.id] = server
        servers.append(server)
        server.start()
        return server
    }

    /// Restarts every server (the status popover's Restart).
    public func restartServers() {
        for server in servers { server.restart() }
    }

    private func sendOpen(_ document: OpenDocument, to server: LanguageServer) {
        server.notify("textDocument/didOpen", ["textDocument": [
            "uri": .string(document.uri), "languageId": .string(document.languageID),
            "version": .number(Double(document.version)), "text": .string(document.text as String),
        ]])
    }

    private func forward(_ changes: [FileEventStream.Change]) {
        let ready = servers.filter(\.isReady)
        guard !ready.isEmpty else { return }
        // Open documents are the editor's, not the disk's.
        let events: [JSON] = changes.filter { documents[$0.path] == nil }.map {
            ["uri": .string(LSP.uri($0.path)), "type": .number(Double($0.kind.rawValue))]
        }
        guard !events.isEmpty else { return }
        for server in ready { server.notify("workspace/didChangeWatchedFiles", ["changes": .array(events)]) }
    }

    // MARK: EditorIntelligence: documents

    public func documentOpened(path: String, language: SyntaxLanguage?, text: String) {
        lastUsed = Date()
        if let document = documents[path] {
            document.editors += 1
            if document.text as String != text {
                documentChanged(path: path, replacing: NSRange(location: 0, length: document.text.length), with: text)
            }
            return
        }
        let document = OpenDocument(path: path, language: language, text: text)
        documents[path] = document
        // Called from an editor's view update: what publishes (the index's
        // phase, a server's state) waits for the next turn of the run loop.
        DispatchQueue.main.async { [weak self, weak document] in
            guard let self, let document, self.documents[path] === document else { return }
            self.activate()
            if let server = self.server(for: language), server.isReady { self.sendOpen(document, to: server) }
        }
    }

    public func documentChanged(path: String, replacing range: NSRange, with text: String) {
        guard let document = documents[path], NSMaxRange(range) <= document.text.length else { return }
        lastUsed = Date()
        let start = document.lines.position(of: range.location)
        let end = document.lines.position(of: NSMaxRange(range))
        let replacement = text as NSString
        document.text.replaceCharacters(in: range, with: text)
        document.lines.apply(replacing: range, with: replacement)
        document.version += 1
        guard let server = existingServer(for: document.language), server.isReady else { return }
        let change: JSON = server.incrementalSync
            ? ["range": LSP.range(start, end), "text": .string(text)]
            : ["text": .string(document.text as String)]
        server.notify("textDocument/didChange", [
            "textDocument": ["uri": .string(document.uri), "version": .number(Double(document.version))],
            "contentChanges": [change],
        ])
    }

    public func documentClosed(path: String) {
        guard let document = documents[path] else { return }
        document.editors -= 1
        guard document.editors <= 0 else { return }
        documents[path] = nil
        if let server = existingServer(for: document.language), server.isReady {
            server.notify("textDocument/didClose", ["textDocument": ["uri": .string(document.uri)]])
        }
    }

    private func existingServer(for language: SyntaxLanguage?) -> LanguageServer? {
        guard let language, let spec = ServerCatalog.spec(for: language) else { return nil }
        return serverByID[spec.id]
    }

    public func triggerCharacters(path: String) -> Set<String> {
        guard let document = documents[path] else { return [] }
        if let server = existingServer(for: document.language), server.isReady { return server.triggerCharacters }
        // Before the server is up: a dot opens member names from the index.
        return ["."]
    }

    // MARK: EditorIntelligence: completion

    public func complete(path: String, offset: Int, trigger: CompletionTrigger) async -> CompletionAnswer {
        guard let document = documents[path] else { return CompletionAnswer(items: []) }
        lastUsed = Date()
        let offset = min(offset, document.text.length)
        let hyphen = document.language?.completesHyphenatedWords ?? false
        var start = offset
        while start > 0, WordCounts.isWordCharacter(document.text.character(at: start - 1), hyphen: hyphen) { start -= 1 }
        let prefix = document.text.substring(with: NSRange(location: start, length: offset - start))
        let afterDot = start > 0 && document.text.character(at: start - 1) == 0x2E
            && !(start > 1 && document.text.character(at: start - 2) == 0x2E)

        var status: String?
        if let server = server(for: document.language) {
            switch server.state {
            case .ready:
                if let answer = await serverCompletion(server, document: document, offset: offset, trigger: trigger),
                   !answer.items.isEmpty {
                    return answer
                }
            case .installing: status = "Installing the \(server.name) language server…"
            case .starting, .idle: status = "\(server.name) is starting…"
            case .unavailable(let why): status = why
            case .failed(let why): status = "\(server.name): \(why)"
            case .stopped: status = nil
            }
            if server.isReady, let work = server.work.first {
                status = [work.title, work.message].compactMap { $0 }.joined(separator: " · ")
            }
        }
        var items = fallbackItems(document: document, prefix: prefix, start: start, offset: offset, afterDot: afterDot)
        if items.isEmpty, status == nil, prefix.isEmpty, !afterDot { items = [] }
        return CompletionAnswer(items: items, isIncomplete: prefix.isEmpty && !afterDot, status: status)
    }

    private func serverCompletion(_ server: LanguageServer, document: OpenDocument, offset: Int,
                                  trigger: CompletionTrigger) async -> CompletionAnswer? {
        let context: JSON
        switch trigger {
        case .invoked: context = ["triggerKind": 1]
        case .character(let c): context = ["triggerKind": 2, "triggerCharacter": .string(c)]
        case .incomplete: context = ["triggerKind": 3]
        }
        let params: JSON = [
            "textDocument": ["uri": .string(document.uri)],
            "position": LSP.position(document.lines.position(of: offset)),
            "context": context,
        ]
        guard let result = try? await withTimeout(seconds: 10, { try await server.request("textDocument/completion", params) })
        else { return nil }
        let list = result.array ?? result["items"]?.array ?? []
        let defaults = result["itemDefaults"]
        rawItems = rawItems.filter { $0.key > nextItemID - 5000 }
        var items: [CodeCompletion] = []
        items.reserveCapacity(list.count)
        for raw in list {
            guard let item = convert(raw, defaults: defaults, server: server, document: document) else { continue }
            rawItems[item.id] = (server, raw)
            items.append(item)
        }
        return CompletionAnswer(items: items, isIncomplete: result["isIncomplete"]?.bool ?? false)
    }

    private func convert(_ raw: JSON, defaults: JSON?, server: LanguageServer, document: OpenDocument) -> CodeCompletion? {
        guard let label = raw["label"]?.string else { return nil }
        let id = nextItemID
        nextItemID += 1
        func range(_ json: JSON?) -> NSRange? {
            guard let s = LSP.lineCharacter(json?["start"]), let e = LSP.lineCharacter(json?["end"]) else { return nil }
            let a = document.lines.offset(line: s.line, character: s.character)
            let b = document.lines.offset(line: e.line, character: e.character)
            return NSRange(location: a, length: max(0, b - a))
        }
        var insertRange: NSRange?
        var replaceRange: NSRange?
        var insertText = raw["insertText"]?.string ?? label
        if let edit = raw["textEdit"] {
            insertText = edit["newText"]?.string ?? insertText
            if edit["insert"] != nil {
                insertRange = range(edit["insert"])
                replaceRange = range(edit["replace"])
            } else {
                insertRange = range(edit["range"])
            }
        } else if let editRange = defaults?["editRange"] {
            if editRange["insert"] != nil {
                insertRange = range(editRange["insert"])
                replaceRange = range(editRange["replace"])
            } else {
                insertRange = range(editRange)
            }
            insertText = raw["textEditText"]?.string ?? insertText
        }
        let format = raw["insertTextFormat"]?.int ?? defaults?["insertTextFormat"]?.int ?? 1
        let additional: [CodeTextEdit] = (raw["additionalTextEdits"]?.array ?? []).compactMap { edit in
            guard let r = range(edit["range"]), let text = edit["newText"]?.string else { return nil }
            return CodeTextEdit(range: r, text: text)
        }
        let commit = (raw["commitCharacters"]?.array ?? defaults?["commitCharacters"]?.array ?? []).compactMap(\.string)
        let tags = raw["tags"]?.array?.compactMap(\.int) ?? []
        return CodeCompletion(
            id: id, label: label,
            labelDetail: raw["labelDetails"]?["detail"]?.string,
            labelDescription: raw["labelDetails"]?["description"]?.string,
            detail: raw["detail"]?.string,
            documentation: Self.markdown(raw["documentation"]),
            kind: raw["kind"]?.int.flatMap(CompletionKind.init(rawValue:)) ?? .text,
            filterText: raw["filterText"]?.string, sortText: raw["sortText"]?.string,
            preselect: raw["preselect"]?.bool ?? false,
            deprecated: raw["deprecated"]?.bool ?? false || tags.contains(1),
            insertText: insertText, isSnippet: format == 2,
            insertRange: insertRange, replaceRange: replaceRange,
            additionalEdits: additional, commitCharacters: commit,
            source: .server(server.name),
            needsResolve: server.resolveProvider)
    }

    private static func markdown(_ json: JSON?) -> String? {
        guard let json else { return nil }
        if let text = json.string { return text.isEmpty ? nil : text }
        guard let value = json["value"]?.string, !value.isEmpty else { return nil }
        if json["kind"]?.string == "plaintext" { return value }
        return value
    }

    public func resolve(_ item: CodeCompletion, path: String) async -> CodeCompletion {
        guard case .server = item.source, item.needsResolve, let entry = rawItems[item.id],
              entry.server.isReady, let document = documents[path] else { return item }
        guard let resolved = try? await withTimeout(seconds: 5, { try await entry.server.request("completionItem/resolve", entry.item) })
        else { return item }
        var updated = item
        updated.needsResolve = false
        if let detail = resolved["detail"]?.string, !detail.isEmpty { updated.detail = detail }
        if let documentation = Self.markdown(resolved["documentation"]) { updated.documentation = documentation }
        if let edits = resolved["additionalTextEdits"]?.array {
            updated.additionalEdits = edits.compactMap { edit in
                guard let s = LSP.lineCharacter(edit["range"]?["start"]), let e = LSP.lineCharacter(edit["range"]?["end"]),
                      let text = edit["newText"]?.string else { return nil }
                let a = document.lines.offset(line: s.line, character: s.character)
                let b = document.lines.offset(line: e.line, character: e.character)
                return CodeTextEdit(range: NSRange(location: a, length: max(0, b - a)), text: text)
            }
        }
        // Servers put what to insert in the resolved item too: typescript-
        // language-server adds a function's call snippet (`fn(${1:a})`) only
        // here.
        if let edit = resolved["textEdit"], let text = edit["newText"]?.string {
            updated.insertText = text
            func range(_ json: JSON?) -> NSRange? {
                guard let s = LSP.lineCharacter(json?["start"]), let e = LSP.lineCharacter(json?["end"]) else { return nil }
                let a = document.lines.offset(line: s.line, character: s.character)
                let b = document.lines.offset(line: e.line, character: e.character)
                return NSRange(location: a, length: max(0, b - a))
            }
            if edit["insert"] != nil {
                updated.insertRange = range(edit["insert"]) ?? updated.insertRange
                updated.replaceRange = range(edit["replace"]) ?? updated.replaceRange
            } else if let r = range(edit["range"]) {
                updated.insertRange = r
            }
        } else if let text = resolved["insertText"]?.string {
            updated.insertText = text
        }
        if let format = resolved["insertTextFormat"]?.int { updated.isSnippet = format == 2 }
        return updated
    }

    // MARK: Without a server

    /// The index's names (member names after a dot), this document's
    /// words and the language's keywords.
    private func fallbackItems(document: OpenDocument, prefix: String, start: Int, offset: Int, afterDot: Bool) -> [CodeCompletion] {
        var items: [CodeCompletion] = []
        var seen = Set<String>()
        let range = NSRange(location: start, length: offset - start)
        func add(_ label: String, kind: CompletionKind, source: CodeCompletion.Source, description: String? = nil, sortRank: Int) {
            guard label != prefix, seen.insert(label).inserted else { return }
            items.append(CodeCompletion(id: nextItemID, label: label, labelDescription: description, kind: kind,
                                        sortText: String(format: "%d%08d", sortRank, items.count),
                                        insertRange: range, source: source))
            nextItemID += 1
        }
        let hyphen = document.language?.completesHyphenatedWords ?? false
        var counts = WordCounts.collect(document.text, hyphen: hyphen)
        if !prefix.isEmpty {
            // The word being typed is in the text once: not a suggestion.
            var end = offset
            while end < document.text.length, WordCounts.isWordCharacter(document.text.character(at: end), hyphen: hyphen) { end += 1 }
            let typed = document.text.substring(with: NSRange(location: start, length: end - start))
            if let n = counts.words[typed] { counts.words[typed] = n > 1 ? n - 1 : nil }
            if let n = counts.members[typed] { counts.members[typed] = n > 1 ? n - 1 : nil }
        }
        let local = afterDot ? counts.members : counts.words
        let first = prefix.utf8.first.map { $0 | 0x20 }
        for (word, _) in local.sorted(by: { $0.value > $1.value }) where first == nil || word.utf8.first.map({ $0 | 0x20 }) == first {
            add(word, kind: afterDot ? .property : .text, source: .words, sortRank: 1)
        }
        if let language = document.language {
            for name in index.names(for: language, prefix: prefix, members: afterDot) {
                add(name.name, kind: Self.kind(name.kind), source: .index,
                    description: (name.path as NSString).lastPathComponent, sortRank: 2)
            }
            if !afterDot, let first {
                for keyword in language.completionKeywords where keyword.utf8.first.map({ $0 | 0x20 }) == first {
                    add(keyword, kind: .keyword, source: .keyword, sortRank: 3)
                }
            }
        }
        return items
    }

    static func kind(_ symbolKind: String) -> CompletionKind {
        switch symbolKind {
        case "function", "macro": return .function
        case "method": return .method
        case "class": return .class
        case "interface", "protocol", "trait": return .interface
        case "type", "typealias": return .interface
        case "enum": return .enum
        case "enum_variant", "enumMember", "case": return .enumMember
        case "struct": return .struct
        case "constant": return .constant
        case "property", "member": return .property
        case "field": return .field
        case "module", "namespace", "package": return .module
        case "constructor": return .constructor
        default: return .variable
        }
    }
}
