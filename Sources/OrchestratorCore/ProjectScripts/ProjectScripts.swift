import Foundation

/// A runnable command the project's build system already defines — a
/// Makefile target, a `package.json` script, a `just` recipe, a Gradle
/// task, a Fastlane lane… — offered wherever the app asks for a command, so
/// it's picked instead of typed: the New Run Configuration sheet ("From
/// project").
public struct ProjectScript: Equatable, Hashable, Sendable, Identifiable {
    /// Where it came from — the picker groups by this ("Makefile",
    /// "package.json", "Gradle").
    public let source: String
    /// Short name inside its source (`relaunch`, `build`, `assembleRelease`).
    public let name: String
    /// The shell command line that runs it from the project root.
    public let command: String
    /// What it does: its description (a `## help` / `desc:` / comment) or
    /// what it runs (a script body, the first recipe line); may be empty.
    public let detail: String

    public var id: String { command }

    public init(source: String, name: String, command: String, detail: String = "") {
        self.source = source
        self.name = name
        self.command = command
        self.detail = detail
    }
}

/// Filesystem-only detection (no subprocess — safe to call from a
/// detached task on any project root). Each build system contributes its
/// entries in the order the file lists them; sources are ordered by how
/// specific they are to the repo (a Makefile before a generic `go test`).
public enum ProjectScripts {
    public static func detect(projectRoot: String) -> [ProjectScript] {
        let fm = FileManager.default
        func path(_ name: String) -> String { (projectRoot as NSString).appendingPathComponent(name) }
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: path(name)) }
        func read(_ name: String) -> String? { try? String(contentsOfFile: path(name), encoding: .utf8) }
        var out: [ProjectScript] = []

        for mk in ["Makefile", "makefile", "GNUmakefile"] {
            if let text = read(mk) {
                out += makeTargets(text).map { ProjectScript(source: mk, name: $0.name, command: "make \($0.name)", detail: $0.detail) }
                break
            }
        }
        for jf in ["justfile", "Justfile", ".justfile"] {
            if let text = read(jf) {
                out += justRecipes(text).map { ProjectScript(source: "justfile", name: $0.name, command: "just \($0.name)", detail: $0.detail) }
                break
            }
        }
        for tf in ["Taskfile.yml", "Taskfile.yaml", "taskfile.yml", "taskfile.yaml"] {
            if let text = read(tf) {
                out += taskfileTasks(text).map { ProjectScript(source: "Taskfile", name: $0.name, command: "task \($0.name)", detail: $0.detail) }
                break
            }
        }
        for mise in ["mise.toml", ".mise.toml"] {
            if let text = read(mise) {
                out += tomlTables(text, prefix: "tasks").map { ProjectScript(source: "mise", name: $0.name, command: "mise run \($0.name)", detail: $0.detail) }
                break
            }
        }
        if exists("package.json") {
            let pm = nodePackageManager(exists: exists)
            out += packageJSONScripts(json: read("package.json") ?? "").map {
                ProjectScript(source: "package.json", name: $0.name, command: $0.name == "test" || $0.name == "start" ? "\(pm) \($0.name)" : "\(pm) run \($0.name)", detail: $0.detail)
            }
        }
        for deno in ["deno.json", "deno.jsonc"] {
            if let text = read(deno) {
                out += packageJSONScripts(json: stripJSONComments(text), key: "tasks").map {
                    ProjectScript(source: deno, name: $0.name, command: "deno task \($0.name)", detail: $0.detail)
                }
                break
            }
        }
        if exists("composer.json") {
            out += packageJSONScripts(json: read("composer.json") ?? "").map {
                ProjectScript(source: "composer.json", name: $0.name, command: "composer run-script \($0.name)", detail: $0.detail)
            }
        }
        if exists("Package.swift") {
            out += [
                ProjectScript(source: "Swift Package", name: "build", command: "swift build"),
                ProjectScript(source: "Swift Package", name: "build (release)", command: "swift build -c release"),
                ProjectScript(source: "Swift Package", name: "test", command: "swift test"),
            ]
        }
        out += xcodeSchemes(projectRoot: projectRoot)
        if let fastfile = read("fastlane/Fastfile") {
            out += fastlaneLanes(fastfile).map { ProjectScript(source: "Fastlane", name: $0.name, command: "bundle exec fastlane \($0.name)", detail: $0.detail) }
        }
        if exists("gradlew") || exists("build.gradle") || exists("build.gradle.kts") || exists("settings.gradle") || exists("settings.gradle.kts") {
            let gradle = exists("gradlew") ? "./gradlew" : "gradle"
            let isAndroid = exists("app/build.gradle") || exists("app/build.gradle.kts") || exists("android/gradlew")
            let tasks = isAndroid
                ? ["assembleDebug", "assembleRelease", "bundleRelease", "installDebug", "test", "connectedAndroidTest", "lint"]
                : ["build", "test", "assemble", "check"]
            out += tasks.map { ProjectScript(source: "Gradle", name: $0, command: "\(gradle) \($0)") }
        }
        if exists("android/gradlew") && !exists("gradlew") {
            out += ["assembleDebug", "assembleRelease", "bundleRelease"].map {
                ProjectScript(source: "Gradle (android/)", name: $0, command: "cd android && ./gradlew \($0)")
            }
        }
        if exists("pubspec.yaml") {
            out += [
                ("test", "flutter test"), ("build ios", "flutter build ios"), ("build apk", "flutter build apk"),
                ("build appbundle", "flutter build appbundle"), ("build macos", "flutter build macos"), ("build web", "flutter build web"),
            ].map { ProjectScript(source: "Flutter", name: $0.0, command: $0.1) }
        }
        if exists("go.mod") {
            out += [("build", "go build ./..."), ("test", "go test ./..."), ("vet", "go vet ./..."), ("install", "go install ./...")]
                .map { ProjectScript(source: "Go", name: $0.0, command: $0.1) }
        }
        if exists("Cargo.toml") {
            out += [("build", "cargo build"), ("build --release", "cargo build --release"), ("test", "cargo test"),
                    ("clippy", "cargo clippy --all-targets"), ("install", "cargo install --path .")]
                .map { ProjectScript(source: "Cargo", name: $0.0, command: $0.1) }
        }
        if let pyproject = read("pyproject.toml") {
            out += tomlTasks(pyproject, table: "tool.poe.tasks").map { ProjectScript(source: "poe", name: $0.name, command: "poe \($0.name)", detail: $0.detail) }
            out += tomlTasks(pyproject, table: "tool.pdm.scripts").map { ProjectScript(source: "PDM", name: $0.name, command: "pdm run \($0.name)", detail: $0.detail) }
        }
        if exists("pyproject.toml") || exists("setup.py") || exists("pytest.ini") || exists("tox.ini") {
            var py: [(String, String)] = [("pytest", "pytest -q")]
            if exists("uv.lock") { py += [("uv sync", "uv sync"), ("uv build", "uv build")] }
            else if exists("poetry.lock") { py += [("poetry install", "poetry install"), ("poetry build", "poetry build")] }
            if exists("tox.ini") { py.append(("tox", "tox")) }
            out += py.map { ProjectScript(source: "Python", name: $0.0, command: $0.1) }
        }
        if exists("Rakefile") {
            out += rakeTasks(read("Rakefile") ?? "").map { ProjectScript(source: "Rakefile", name: $0.name, command: "bundle exec rake \($0.name)", detail: $0.detail) }
        }
        if exists("mix.exs") {
            out += [("compile", "mix compile"), ("test", "mix test"), ("release", "MIX_ENV=prod mix release")]
                .map { ProjectScript(source: "Mix", name: $0.0, command: $0.1) }
        }
        if exists("CMakeLists.txt") {
            out += [("configure", "cmake -S . -B build"), ("build", "cmake --build build"), ("test", "ctest --test-dir build")]
                .map { ProjectScript(source: "CMake", name: $0.0, command: $0.1) }
        }
        if exists("Dockerfile") {
            let tag = (projectRoot as NSString).lastPathComponent.lowercased().replacingOccurrences(of: " ", with: "-")
            out.append(ProjectScript(source: "Docker", name: "build", command: "docker build -t \(tag) ."))
        }
        if exists("docker-compose.yml") || exists("docker-compose.yaml") || exists("compose.yml") || exists("compose.yaml") {
            out += [("up", "docker compose up -d --build"), ("down", "docker compose down")]
                .map { ProjectScript(source: "Compose", name: $0.0, command: $0.1) }
        }

        var seen = Set<String>()
        return out.filter { seen.insert($0.command).inserted }
    }

    // MARK: - Parsers (pure)

    /// Explicit Makefile targets: `name:` / `name: deps` at column 0.
    /// Skips `.PHONY`-style special targets, pattern rules (`%.o:`),
    /// variable assignments (`X := 1`, `X ?= y`), target-specific variables
    /// (`t: X = 1`), recipe lines (tab-led), and targets with path
    /// characters. Order preserved, first wins. The detail is a `## help`
    /// comment on the line (the self-documenting Makefile convention), else
    /// the comment above, else the first recipe line.
    static func makeTargets(_ text: String) -> [(name: String, detail: String)] {
        var out: [(name: String, detail: String)] = []
        var seen = Set<String>()
        var comment: String?
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        for (i, line) in lines.enumerated() {
            if line.hasPrefix("#") {
                comment = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                continue
            }
            defer { if !line.hasPrefix("\t") { comment = nil } }
            guard let first = line.first, first != "\t", !first.isWhitespace else { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let head = String(line[..<colon])
            let rest = line[line.index(after: colon)...]
            if rest.first == "=" { continue }          // `X := 1`
            if head.contains("=") { continue }          // `X ?= y` / `X = a:b`
            if head.contains("%") || head.contains("$") || head.contains("/") { continue }
            let help = rest.range(of: "##")
            let deps = help.map { rest[..<$0.lowerBound] } ?? rest
            if deps.contains("=") { continue }          // `target: VAR = value`
            var recipe = ""
            if i + 1 < lines.count, lines[i + 1].hasPrefix("\t") {
                recipe = lines[i + 1].trimmingCharacters(in: .whitespaces)
                if recipe.hasPrefix("@") { recipe.removeFirst() }
            }
            let detail = help.map { rest[$0.upperBound...].trimmingCharacters(in: .whitespaces) } ?? comment ?? recipe
            for tgt in head.split(whereSeparator: { $0 == " " }) {
                let name = String(tgt)
                guard !name.isEmpty, !name.hasPrefix("."), isPlainName(name), seen.insert(name).inserted else { continue }
                out.append((name, detail))
            }
        }
        return out
    }

    /// `just` recipes: `name:` or `name arg1 arg2:` at column 0 (an optional
    /// quiet `@`), ignoring private recipes (`_`-prefixed or `[private]`),
    /// aliases, settings, exports, imports, modules and assignments. The
    /// detail is the `# comment` above, else the recipe's first line.
    static func justRecipes(_ text: String) -> [(name: String, detail: String)] {
        var out: [(name: String, detail: String)] = []
        var comment: String?
        var isPrivate = false
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        for (i, line) in lines.enumerated() {
            if line.hasPrefix("#") {
                if !line.hasPrefix("#!") { comment = line.dropFirst().trimmingCharacters(in: .whitespaces) }
                continue
            }
            if line.hasPrefix("[") {
                if line.contains("private") { isPrivate = true }
                continue
            }
            defer {
                if line.isEmpty { comment = nil }
                else if let f = line.first, !f.isWhitespace { comment = nil; isPrivate = false }
            }
            guard let first = line.first, !first.isWhitespace, first != "@" || line.count > 1 else { continue }
            var body = line
            if body.hasPrefix("@") { body.removeFirst() }
            guard let colon = body.firstIndex(of: ":"), !body[body.index(after: colon)...].hasPrefix("=") else { continue }
            let head = body[..<colon]
            guard let name = head.split(separator: " ").first.map(String.init), !name.hasPrefix("_"), !isPrivate,
                  name != "alias", name != "set", name != "export", name != "import", name != "mod", isPlainName(name) else { continue }
            var recipe = ""
            if i + 1 < lines.count, let f = lines[i + 1].first, f == " " || f == "\t" {
                recipe = lines[i + 1].trimmingCharacters(in: .whitespaces)
                if recipe.hasPrefix("@") { recipe.removeFirst() }
            }
            out.append((name, comment ?? recipe))
        }
        return out
    }

    /// Taskfile: the keys directly under a top-level `tasks:` block, with
    /// their `desc:` / `summary:` (or the `name: cmd` shorthand's command);
    /// `internal: true` tasks are left out.
    static func taskfileTasks(_ text: String) -> [(name: String, detail: String)] {
        var out: [(name: String, detail: String)] = []
        var hidden = Set<String>()
        var inTasks = false
        var indent: Int?
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let lead = line.prefix { $0 == " " }.count
            if lead == 0 {
                inTasks = trimmed == "tasks:"
                indent = nil
                continue
            }
            guard inTasks else { continue }
            if indent == nil { indent = lead }
            if lead == indent, let colon = keyColon(trimmed) {
                let name = String(trimmed[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                guard isPlainName(name) else { continue }
                let rest = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                out.append((name, rest.hasPrefix("#") ? "" : unquote(rest)))
            } else if let last = out.last, lead > (indent ?? 0) {
                for key in ["desc:", "summary:"] where trimmed.hasPrefix(key) && last.detail.isEmpty {
                    out[out.count - 1].detail = unquote(String(trimmed.dropFirst(key.count)))
                }
                if trimmed.replacingOccurrences(of: " ", with: "") == "internal:true" { hidden.insert(last.name) }
            }
        }
        return out.filter { !hidden.contains($0.name) }
    }

    /// The colon ending a YAML key: after the closing quote of a quoted key
    /// (`"docs:serve":`), else the first one.
    private static func keyColon(_ s: String) -> String.Index? {
        if let q = s.first, q == "\"" || q == "'", let close = s.dropFirst().firstIndex(of: q) {
            return s[s.index(after: close)...].firstIndex(of: ":")
        }
        return s.firstIndex(of: ":")
    }

    /// `<key>` entries of a `package.json` / `composer.json` / `deno.json`
    /// in file order, with what each runs (Composer's array form joined
    /// with ` && `, an object's `command`).
    static func packageJSONScripts(json: String, key: String = "scripts") -> [(name: String, detail: String)] {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = obj[key] as? [String: Any] else { return [] }
        func body(_ value: Any?) -> String {
            if let s = value as? String { return s }
            if let list = value as? [String] { return list.joined(separator: " && ") }
            if let o = value as? [String: Any], let c = o["command"] as? String { return c }
            return ""
        }
        // JSONSerialization loses order; recover it from the source text.
        let keys = Set(scripts.keys)
        var ordered: [String] = []
        if let range = json.range(of: "\"\(key)\"") {
            let tail = json[range.upperBound...]
            var seen = Set<String>()
            var i = tail.startIndex
            while i < tail.endIndex, let open = tail[i...].firstIndex(of: "\"") {
                let after = tail.index(after: open)
                guard let close = tail[after...].firstIndex(of: "\"") else { break }
                let token = String(tail[after..<close])
                if keys.contains(token), seen.insert(token).inserted {
                    ordered.append(token)
                    if ordered.count == keys.count { break }
                }
                i = tail.index(after: close)
            }
        }
        let names = ordered.count == keys.count ? ordered : scripts.keys.sorted()
        return names.map { ($0, body(scripts[$0])) }
    }

    /// Drops `//` and `/* */` comments outside strings (`deno.jsonc`).
    static func stripJSONComments(_ text: String) -> String {
        var out = ""
        var chars = Array(text)[...]
        var inString = false
        while let c = chars.popFirst() {
            if inString {
                out.append(c)
                if c == "\\", let next = chars.popFirst() { out.append(next) } else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
                out.append(c)
            } else if c == "/", chars.first == "/" {
                while let n = chars.first, n != "\n" { chars.removeFirst() }
            } else if c == "/", chars.first == "*" {
                chars.removeFirst()
                while let n = chars.popFirst() { if n == "*", chars.first == "/" { chars.removeFirst(); break } }
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// `[<prefix>.name]` tables (mise's `[tasks.build]`), with `description`
    /// (else `run`) as the detail.
    static func tomlTables(_ text: String, prefix: String) -> [(name: String, detail: String)] {
        var out: [(name: String, detail: String)] = []
        var current: Int?
        var described = false
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                current = nil
                let header = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                if header.hasPrefix(prefix + "."), !line.hasPrefix("[[") {
                    out.append((unquote(String(header.dropFirst(prefix.count + 1))), ""))
                    current = out.count - 1
                    described = false
                }
                continue
            }
            guard let current, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = unquote(line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces))
            if key == "description" { out[current].detail = value; described = true }
            else if key == "run", !described, out[current].detail.isEmpty { out[current].detail = value }
        }
        return out
    }

    /// The keys of one `[table]` (`[tool.poe.tasks]`: `test = "pytest"`),
    /// then its `[table.name]` sub-tables. Private (`_`) names are left out.
    static func tomlTasks(_ text: String, table: String) -> [(name: String, detail: String)] {
        var out: [(name: String, detail: String)] = []
        var inTable = false
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inTable = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")) == table
                continue
            }
            guard inTable, !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let name = unquote(line[..<eq].trimmingCharacters(in: .whitespaces))
            guard !name.contains("."), !name.hasPrefix("_") else { continue }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("{"), let range = value.range(of: #"(cmd|shell|script|call)\s*=\s*"[^"]*""#, options: .regularExpression),
               let quote = value[range].firstIndex(of: "\"") {
                value = String(value[range][quote...])
            }
            out.append((name, unquote(value)))
        }
        out += tomlTables(text, prefix: table).filter { sub in !out.contains { $0.name == sub.name } && !sub.name.hasPrefix("_") }
        return out
    }

    private static func unquote(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if !t.hasPrefix("\""), !t.hasPrefix("'"), let hash = t.range(of: " #") { t = String(t[..<hash.lowerBound]) }
        for q in ["\"\"\"", "'''", "\"", "'"] where t.hasPrefix(q) && t.hasSuffix(q) && t.count >= q.count * 2 {
            return String(t.dropFirst(q.count).dropLast(q.count))
        }
        return t
    }

    /// Shared Xcode schemes (`*.xcodeproj|xcworkspace/xcshareddata/xcschemes/*.xcscheme`)
    /// at the project root, and one level down for iOS-in-subfolder layouts
    /// (React Native `ios/`, Flutter `ios/` / `macos/`).
    static func xcodeSchemes(projectRoot: String) -> [ProjectScript] {
        let fm = FileManager.default
        var out: [ProjectScript] = []
        func scan(dir: String, prefix: String) {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            let containers = entries.filter { $0.hasSuffix(".xcworkspace") || $0.hasSuffix(".xcodeproj") }
                .sorted { a, b in
                    if a.hasSuffix(".xcworkspace") != b.hasSuffix(".xcworkspace") { return a.hasSuffix(".xcworkspace") }
                    return a < b
                }
            for c in containers {
                let schemesDir = (dir as NSString).appendingPathComponent("\(c)/xcshareddata/xcschemes")
                guard let files = try? fm.contentsOfDirectory(atPath: schemesDir) else { continue }
                let flag = c.hasSuffix(".xcworkspace") ? "-workspace" : "-project"
                for f in files.filter({ $0.hasSuffix(".xcscheme") }).sorted() {
                    let scheme = String(f.dropLast(".xcscheme".count))
                    let cmd = "\(prefix)xcodebuild \(flag) \(shellWord(c)) -scheme \(shellWord(scheme)) build"
                    out.append(ProjectScript(source: "Xcode (\(c))", name: scheme, command: cmd))
                }
            }
        }
        scan(dir: projectRoot, prefix: "")
        for sub in ["ios", "macos"] {
            let d = (projectRoot as NSString).appendingPathComponent(sub)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue { scan(dir: d, prefix: "cd \(sub) && ") }
        }
        return out
    }

    /// Fastlane lanes: `lane :name do` (any platform block), skipping
    /// private lanes.
    static func fastlaneLanes(_ text: String) -> [(name: String, detail: String)] {
        var out: [(name: String, detail: String)] = []
        var desc: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("desc ") { desc = unquote(String(line.dropFirst(5))); continue }
            guard line.hasPrefix("lane :") || line.hasPrefix("lane  :") else { continue }
            let afterColon = line.drop { $0 != ":" }.dropFirst()
            let name = String(afterColon.prefix { !$0.isWhitespace && $0 != "," })
            if isPlainName(name) { out.append((name, desc ?? "")) }
            desc = nil
        }
        return out
    }

    /// Rake tasks: `task :name` / `task name:` (symbol or string form),
    /// with the `desc "…"` line above.
    static func rakeTasks(_ text: String) -> [(name: String, detail: String)] {
        var names: [(name: String, detail: String)] = []
        var desc: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("desc ") { desc = unquote(String(line.dropFirst(5))); continue }
            guard line.hasPrefix("task ") || line.hasPrefix("task(") else { continue }
            var rest = line.dropFirst(4).drop { $0 == " " || $0 == "(" }
            if rest.hasPrefix(":") { rest = rest.dropFirst() }
            else if rest.hasPrefix("\"") || rest.hasPrefix("'") { rest = rest.dropFirst() }
            let name = String(rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ":" })
            if !name.isEmpty { names.append((name, desc ?? "")) }
            desc = nil
        }
        return names
    }

    static func nodePackageManager(exists: (String) -> Bool) -> String {
        if exists("pnpm-lock.yaml") { return "pnpm" }
        if exists("yarn.lock") { return "yarn" }
        if exists("bun.lockb") || exists("bun.lock") { return "bun" }
        return "npm"
    }

    private static func isPlainName(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." || $0 == ":" }
    }

    private static func shellWord(_ s: String) -> String {
        s.allSatisfy({ $0.isLetter || $0.isNumber || "._-/".contains($0) }) ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
