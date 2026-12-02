import Foundation
import OrchestratorSyntax

/// One language server the app knows how to find or install and start: the
/// same servers VS Code and Neovim (mason-registry) use, at exact versions.
/// npm servers are installed by the app, per version, into App Support;
/// toolchain servers (sourcekit-lsp, rust-analyzer, gopls) are found on the
/// machine.
struct ServerSpec: Sendable, Identifiable {
    enum Launch: Sendable {
        /// Installed with pnpm into `<App Support>/code-intel/servers/<id>/`:
        /// exact `name@version` packages, `bin` run from its `.bin`.
        case npm(packages: [String], bin: String, arguments: [String])
        /// A program found on PATH (or in the listed folders), or through
        /// `xcrun --find`.
        case system(names: [String], xcrun: String?, arguments: [String], installHint: String)
    }

    let id: String
    let name: String
    let languages: Set<SyntaxLanguage>
    let launch: Launch
    /// `initializationOptions` for a worktree.
    var initializationOptions: @Sendable (_ root: String, _ installDir: String?) -> JSON? = { _, _ in nil }
    /// What `workspace/configuration` and `didChangeConfiguration` answer.
    var settings: JSON = .object([:])

    /// The LSP language id of a file.
    static func languageID(path: String, language: SyntaxLanguage) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch language {
        case .typescript: return "typescript"
        case .tsx: return "typescriptreact"
        case .javascript: return ext == "jsx" ? "javascriptreact" : "javascript"
        case .json: return ext == "jsonc" || ext == "json5" ? "jsonc" : "json"
        case .bash: return "shellscript"
        case .markdown, .markdownInline: return "markdown"
        default: return language.rawValue
        }
    }
}

enum ServerCatalog {
    static let all: [ServerSpec] = [typescript, python, css, html, json, yaml, bash, dockerfile, swift, rust, go]

    static func spec(for language: SyntaxLanguage) -> ServerSpec? {
        all.first { $0.languages.contains(language) }
    }

    static let typescript: ServerSpec = {
        var spec = ServerSpec(
            id: "typescript", name: "TypeScript", languages: [.typescript, .tsx, .javascript],
            // TypeScript 7 dropped lib/tsserver.js, which the server needs
            // (mason-registry pins the same pair).
            launch: .npm(packages: ["typescript-language-server@6.0.3", "typescript@6.0.3"],
                         bin: "typescript-language-server", arguments: ["--stdio"]))
        spec.initializationOptions = { root, installDir in
            // The worktree's own TypeScript when it has one the server can
            // run (≤ 6, with lib/tsserver.js), else the one installed with it.
            let workspaceLib = (root as NSString).appendingPathComponent("node_modules/typescript/lib")
            let ownLib = installDir.map { ($0 as NSString).appendingPathComponent("node_modules/typescript/lib") }
            let lib = FileManager.default.fileExists(atPath: workspaceLib + "/tsserver.js") ? workspaceLib : ownLib
            var options: [String: JSON] = [
                "hostInfo": .string("orchestrator"),
                "preferences": .object([
                    "includeCompletionsForModuleExports": .bool(true),
                    "includeCompletionsForImportStatements": .bool(true),
                    "includeCompletionsWithSnippetText": .bool(true),
                    "includeCompletionsWithInsertText": .bool(true),
                    "includeAutomaticOptionalChainCompletions": .bool(true),
                    "includeCompletionsWithClassMemberSnippets": .bool(true),
                    "includeCompletionsWithObjectLiteralMethodSnippets": .bool(true),
                    "useLabelDetailsInCompletionEntries": .bool(true),
                    "allowIncompleteCompletions": .bool(true),
                    "importModuleSpecifierPreference": .string("shortest"),
                    "quotePreference": .string("auto"),
                ]),
                "maxTsServerMemory": .number(4096),
            ]
            if let lib { options["tsserver"] = .object(["path": .string(lib)]) }
            return .object(options)
        }
        spec.settings = .object([
            "completions": .object(["completeFunctionCalls": .bool(true)]),
            "typescript": .object(["suggest": .object(["completeFunctionCalls": .bool(true), "autoImports": .bool(true)])]),
            "javascript": .object(["suggest": .object(["completeFunctionCalls": .bool(true), "autoImports": .bool(true)])]),
        ])
        return spec
    }()

    static let python = ServerSpec(
        id: "python", name: "Pyright", languages: [.python],
        launch: .npm(packages: ["pyright@1.1.414"], bin: "pyright-langserver", arguments: ["--stdio"]),
        settings: .object(["python": .object(["analysis": .object([
            "autoImportCompletions": .bool(true), "indexing": .bool(true), "diagnosticMode": .string("openFilesOnly"),
        ])])]))

    private static let extracted = "vscode-langservers-extracted@4.10.0"

    static let css = ServerSpec(
        id: "css", name: "CSS", languages: [.css],
        launch: .npm(packages: [extracted], bin: "vscode-css-language-server", arguments: ["--stdio"]),
        settings: .object(["css": .object(["validate": .bool(true)])]))

    static let html = ServerSpec(
        id: "html", name: "HTML", languages: [.html],
        launch: .npm(packages: [extracted], bin: "vscode-html-language-server", arguments: ["--stdio"]),
        initializationOptions: { _, _ in .object(["provideFormatter": .bool(false), "embeddedLanguages": .object(["css": .bool(true), "javascript": .bool(true)])]) })

    static let json = ServerSpec(
        id: "json", name: "JSON", languages: [.json],
        launch: .npm(packages: [extracted], bin: "vscode-json-language-server", arguments: ["--stdio"]),
        initializationOptions: { _, _ in .object(["provideFormatter": .bool(false)]) })

    static let yaml = ServerSpec(
        id: "yaml", name: "YAML", languages: [.yaml],
        launch: .npm(packages: ["yaml-language-server@1.25.0"], bin: "yaml-language-server", arguments: ["--stdio"]),
        settings: .object(["yaml": .object(["completion": .bool(true), "hover": .bool(true), "schemaStore": .object(["enable": .bool(true)])])]))

    static let bash = ServerSpec(
        id: "bash", name: "Bash", languages: [.bash],
        launch: .npm(packages: ["bash-language-server@5.8.1"], bin: "bash-language-server", arguments: ["start"]))

    static let dockerfile = ServerSpec(
        id: "dockerfile", name: "Dockerfile", languages: [.dockerfile],
        launch: .npm(packages: ["dockerfile-language-server-nodejs@0.15.0"], bin: "docker-langserver", arguments: ["--stdio"]))

    static let swift = ServerSpec(
        id: "swift", name: "Swift", languages: [.swift],
        launch: .system(names: ["sourcekit-lsp"], xcrun: "sourcekit-lsp", arguments: [],
                        installHint: "Install Xcode or a Swift toolchain"))

    static let rust = ServerSpec(
        id: "rust", name: "Rust", languages: [.rust],
        launch: .system(names: ["rust-analyzer"], xcrun: nil, arguments: [],
                        installHint: "rustup component add rust-analyzer"),
        settings: .object(["rust-analyzer": .object(["completion": .object(["autoimport": .object(["enable": .bool(true)])])])]))

    static let go = ServerSpec(
        id: "go", name: "Go", languages: [.go],
        launch: .system(names: ["gopls"], xcrun: nil, arguments: [],
                        installHint: "go install golang.org/x/tools/gopls@latest"),
        settings: .object(["gopls": .object(["completeUnimported": .bool(true), "usePlaceholders": .bool(true)])]))
}
