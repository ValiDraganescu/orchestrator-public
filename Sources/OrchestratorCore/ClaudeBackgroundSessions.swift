import Foundation

/// Claude Code's background daemon can own a conversation: a `/background`
/// from inside the session, or an exit handoff from a Claude started outside
/// `launchCommand`. While that bg process lives, `claude --resume <id>` refuses
/// ("That session is running in the background (<job>). Run `claude attach
/// <job>` …") and drops the terminal at a shell prompt, which is what an
/// Orchestrator crash + rehydrate looked like for every agent so moved.
///
/// Claude Code registers every live process as `<home>/sessions/<pid>.json`
/// (`sessionId`, `kind: "bg"`, `jobId`). Reading it is a directory scan plus
/// `kill(pid, 0)`: no subprocess, so it is safe on the main actor.
public enum ClaudeBackgroundSessions {
    private struct Entry: Decodable {
        let pid: Int32
        let sessionId: String?
        let kind: String?
        let jobId: String?
    }

    /// The daemon's job id (what `claude attach` takes) when `sessionID` is
    /// held by a live background process of this Claude home, else nil.
    public static func liveJobID(sessionID: String, configDir: String?,
                                 isAlive: (Int32) -> Bool = processExists) -> String? {
        let dir = (ClaudeHome.dir(configDir: configDir) as NSString).appendingPathComponent("sessions")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        for name in names where name.hasSuffix(".json") {
            let path = (dir as NSString).appendingPathComponent(name)
            guard let data = FileManager.default.contents(atPath: path),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.sessionId == sessionID, entry.kind == "bg",
                  let job = entry.jobId, !job.isEmpty,
                  isAlive(entry.pid) else { continue }
            return job
        }
        return nil
    }

    public static func processExists(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }
}
