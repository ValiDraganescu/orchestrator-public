import Foundation
import SwiftTreeSitter
import TreeSitterBash
import TreeSitterCSS
import TreeSitterDockerfile
import TreeSitterGo
import TreeSitterHTML
import TreeSitterJavaScript
import TreeSitterJSON
import TreeSitterMarkdown
import TreeSitterMarkdownInline
import TreeSitterPython
import TreeSitterRust
import TreeSitterSql
import TreeSitterSwift
import TreeSitterTOML
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterYAML

/// A language the file viewer highlights. The raw value is the folder of
/// its queries under `syntax-queries/` and the name injections ask for.
public enum SyntaxLanguage: String, CaseIterable, Sendable {
    case bash, css, dockerfile, go, html, javascript, json, markdown
    case markdownInline = "markdown_inline"
    case python, rust, sql, swift, toml, tsx, typescript, yaml

    /// The language for a file, by name then extension; nil = plain text.
    public static func detect(path: String) -> SyntaxLanguage? {
        let name = (path as NSString).lastPathComponent.lowercased()
        switch name {
        case "dockerfile", "containerfile": return .dockerfile
        case ".bashrc", ".zshrc", ".bash_profile", ".zprofile", ".profile", ".envrc": return .bash
        case "cargo.lock", "uv.lock", "poetry.lock": return .toml
        default: break
        }
        if name.hasPrefix("dockerfile.") || name.hasSuffix(".dockerfile") { return .dockerfile }
        switch (name as NSString).pathExtension {
        case "sh", "bash", "zsh": return .bash
        case "css": return .css
        case "go": return .go
        case "html", "htm": return .html
        case "js", "mjs", "cjs", "jsx": return .javascript
        case "json", "jsonc", "json5", "webmanifest", "geojson", "har": return .json
        case "md", "markdown", "mdx": return .markdown
        case "py", "pyi": return .python
        case "rs": return .rust
        case "sql", "psql", "pgsql": return .sql
        case "swift": return .swift
        case "toml": return .toml
        case "tsx": return .tsx
        case "ts", "mts", "cts": return .typescript
        case "yml", "yaml": return .yaml
        default: return nil
        }
    }

    /// The language a fenced code block or an injection names (`ts`,
    /// `shell`, `markdown_inline`…).
    public static func named(_ name: String) -> SyntaxLanguage? {
        let key = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = SyntaxLanguage(rawValue: key) { return exact }
        switch key {
        case "sh", "shell", "zsh", "console": return .bash
        case "js", "jsx", "mjs", "node": return .javascript
        case "ts": return .typescript
        case "py", "python3": return .python
        case "rs": return .rust
        case "postgres", "postgresql", "psql", "pgsql", "mysql", "sqlite", "plsql": return .sql
        case "yml": return .yaml
        case "md": return .markdown
        case "jsonc", "json5": return .json
        case "docker": return .dockerfile
        case "htm", "xml", "svg": return .html
        default: return nil
        }
    }

    var tsLanguage: OpaquePointer {
        switch self {
        case .bash: return tree_sitter_bash()
        case .css: return tree_sitter_css()
        case .dockerfile: return tree_sitter_dockerfile()
        case .go: return tree_sitter_go()
        case .html: return tree_sitter_html()
        case .javascript: return tree_sitter_javascript()
        case .json: return tree_sitter_json()
        case .markdown: return tree_sitter_markdown()
        case .markdownInline: return tree_sitter_markdown_inline()
        case .python: return tree_sitter_python()
        case .rust: return tree_sitter_rust()
        case .sql: return tree_sitter_sql()
        case .swift: return tree_sitter_swift()
        case .toml: return tree_sitter_toml()
        case .tsx: return tree_sitter_tsx()
        case .typescript: return tree_sitter_typescript()
        case .yaml: return tree_sitter_yaml()
        }
    }
}
