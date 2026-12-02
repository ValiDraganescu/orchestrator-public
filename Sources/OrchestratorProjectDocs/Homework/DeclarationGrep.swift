import Foundation
import OrchestratorCore

/// Which files declare a name (D8, rule 3): `git grep -F` over the checkout, the names given
/// as arguments (`-e <name>`, never through a shell), then each matched line checked for
/// `<keyword> <name>` here. One run per batch of `namesPerRun` names, at most `maxRuns` runs,
/// `parallelRuns` at a time; a run still going at the deadline is stopped and its answer dropped.
enum DeclarationGrep {
    static let namesPerRun = 10
    static let maxRuns = 20
    static let parallelRuns = 4

    static let keywords: Set<String> = ["class", "struct", "enum", "protocol", "func", "interface", "type", "def", "fn", "const"]
    private static let keywordBytes: [[UInt8]] = keywords.map { Array($0.utf8) }

    struct Outcome {
        /// Name → the files that declare it, for every name a run answered.
        var declaredIn: [String: Set<String>] = [:]
        var runs = 0
        var cutShort = false
    }

    static func declarations(of names: [String], root: String, deadline: UInt64) async -> Outcome {
        var outcome = Outcome()
        guard !names.isEmpty else { return outcome }
        guard let git = Worktrees.gitExecutable()?.path else { outcome.cutShort = true; return outcome }
        var batches = stride(from: 0, to: names.count, by: namesPerRun).map { Array(names[$0..<min($0 + namesPerRun, names.count)]) }
        if batches.count > maxRuns {
            batches.removeSubrange(maxRuns...)
            outcome.cutShort = true
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-homework-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        let env = environment

        var next = 0
        while next < batches.count {
            let wave = batches[next..<min(next + parallelRuns, batches.count)]
            let remaining = Double(Int64(deadline) - Int64(DispatchTime.now().uptimeNanoseconds)) / 1e9
            // Not worth starting a process that has no time to answer.
            guard remaining > 0.02 else { outcome.cutShort = true; break }
            outcome.runs += wave.count
            let answers = await withTaskGroup(of: [String: Set<String>]?.self) { group in
                for (offset, batch) in wave.enumerated() {
                    let index = next + offset
                    group.addTask {
                        await run(batch, git: git, root: root, environment: env, timeout: remaining,
                                  log: "\(folder)/\(index).log", stdout: "\(folder)/\(index).out")
                    }
                }
                var all: [[String: Set<String>]?] = []
                for await answer in group { all.append(answer) }
                return all
            }
            for answer in answers {
                guard let answer else { outcome.cutShort = true; continue }
                outcome.declaredIn.merge(answer) { a, b in a.union(b) }
            }
            next += wave.count
        }
        return outcome
    }

    /// Nil when git could not answer in time (or failed).
    private static func run(
        _ names: [String], git: String, root: String, environment: [String: String],
        timeout: TimeInterval, log: String, stdout: String
    ) async -> [String: Set<String>]? {
        var args = ["--no-optional-locks", "-c", "core.quotePath=false", "grep", "-F", "-I", "--untracked", "--no-color", "--null"]
        for name in names { args += ["-e", name] }
        args += ["--", ".", ":(exclude,glob)**/Vendor/**", ":(exclude,glob)**/node_modules/**", ":(exclude,glob)**/.build/**"]
        guard let outcome = try? await LoggedProcess.run(git, args, environment: environment, cwd: root, log: log, stdout: stdout, timeout: timeout),
              !outcome.timedOut, outcome.status == 0 || outcome.status == 1,
              let data = FileManager.default.contents(atPath: stdout) else { return nil }
        let wanted = names.map { (name: $0, bytes: Array($0.utf8)) }
        var found: [String: Set<String>] = [:]
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var start = 0
            while start < bytes.count {
                var end = start
                while end < bytes.count, bytes[end] != Byte.newline { end += 1 }
                let line = UnsafeBufferPointer(rebasing: bytes[start..<end])
                start = end + 1
                // `path\0text`
                guard let zero = line.firstIndex(of: 0) else { continue }
                let text = UnsafeBufferPointer(rebasing: line[(zero + 1)...])
                var path: String?
                for (name, needle) in wanted where declares(text, needle) {
                    path = path ?? String(decoding: UnsafeBufferPointer(rebasing: line[..<zero]), as: UTF8.self)
                    found[name, default: []].insert(path!)
                }
            }
        }
        return found
    }

    /// The line holds `<keyword> <name>` with `name` a whole word (`struct FileIndex: …`,
    /// `public func runGit(`, `export type Mention =`).
    static func declares(_ line: UnsafeBufferPointer<UInt8>, _ name: [UInt8]) -> Bool {
        guard let base = line.baseAddress, line.count >= name.count else { return false }
        return name.withUnsafeBufferPointer { n -> Bool in
            var offset = 0
            while offset <= line.count - n.count {
                guard let hit = memmem(base + offset, line.count - offset, n.baseAddress, n.count) else { return false }
                let at = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                offset = at + 1
                let end = at + n.count
                if end < line.count, Byte.isIdentifier(line[end]) { continue }
                // Spaces, then the keyword, then a non-identifier byte (or the line's start) before it.
                var k = at
                while k > 0, line[k - 1] == Byte.space || line[k - 1] == Byte.tab { k -= 1 }
                guard k < at else { continue }
                var w = k
                while w > 0, Byte.isIdentifier(line[w - 1]) { w -= 1 }
                let word = UnsafeBufferPointer(rebasing: line[w..<k])
                if keywordBytes.contains(where: { $0.elementsEqual(word) }) { return true }
            }
            return false
        }
    }
}
