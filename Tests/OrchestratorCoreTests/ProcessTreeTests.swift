import XCTest
@testable import OrchestratorCore

final class ProcessTreeTests: XCTestCase {
    func testTargetsCoverDescendantsInTheirOwnGroups() {
        let table: [ProcessTree.Entry] = [
            .init(pid: 10, ppid: 1, pgid: 10),    // shell
            .init(pid: 11, ppid: 10, pgid: 10),   // launcher, shell's group
            .init(pid: 12, ppid: 11, pgid: 12),   // server in its own group (set -m)
            .init(pid: 13, ppid: 12, pgid: 12),   // its child
            .init(pid: 20, ppid: 1, pgid: 20),    // unrelated
            .init(pid: 30, ppid: 11, pgid: 99),   // joined the app's own group
        ]
        let t = ProcessTree.targets(root: 10, table: table, ownGroup: 99)
        XCTAssertEqual(Set(t.pids), [11, 12, 13, 30])
        XCTAssertEqual(Set(t.groups), [10, 12], "never the app's own group, never an unrelated one")
    }

    /// The `dev.sh` shape: a job-control launcher that traps TERM and whose
    /// servers sit in their own process groups. Signalling only the
    /// launcher's group left the servers orphaned.
    func testTerminateStopsServersInTheirOwnGroups() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ptree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pids = dir.appendingPathComponent("pids").path
        let script = """
            set -m
            trap 'sleep 30' TERM
            sleep 300 </dev/null & echo $! >> \(pids)
            sleep 300 </dev/null & echo $! >> \(pids)
            while true; do sleep 1; done
            """
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
        launcher.arguments = ["-c", script]
        try launcher.run()
        var servers: [pid_t] = []
        for _ in 0..<50 where servers.count < 2 {
            Thread.sleep(forTimeInterval: 0.1)
            servers = ((try? String(contentsOfFile: pids, encoding: .utf8)) ?? "")
                .split(separator: "\n").compactMap { pid_t($0) }
        }
        XCTAssertEqual(servers.count, 2)
        for pid in servers { XCTAssertEqual(getpgid(pid), pid, "each server leads its own group") }

        ProcessTree.terminate(root: launcher.processIdentifier, grace: 0.3)
        Thread.sleep(forTimeInterval: 1.0)
        for pid in servers { XCTAssertNotEqual(kill(pid, 0), 0, "server \(pid) survived") }
        launcher.waitUntilExit()
    }
}
