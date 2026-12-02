import Darwin
import Foundation

/// Whether the Claude that launched this `orc mcp` listens for our channel
/// pushes. Claude Code only does when started with
/// `--dangerously-load-development-channels server:orchestrator` (or
/// `--channels server:orchestrator`); without it, pushes are dropped
/// silently. A session Claude Code re-hosts in its background daemon
/// comes back without the flag, so the app has to type messages in
/// instead (`ControlServer.deliver`). `orc mcp` sends it with `subscribe`.
public enum HostChannels {
    public static func enabled(hostPID: pid_t = getppid()) -> Bool {
        // Can't read the host's arguments: assume the normal launch.
        guard let args = arguments(of: hostPID) else { return true }
        return listens(arguments: args)
    }

    public static func listens(arguments: [String]) -> Bool {
        let flags = ["--dangerously-load-development-channels", "--channels"]
        for (i, arg) in arguments.enumerated() {
            for flag in flags {
                if arg == flag, i + 1 < arguments.count, names(arguments[i + 1]) { return true }
                if arg.hasPrefix(flag + "="), names(String(arg.dropFirst(flag.count + 1))) { return true }
            }
        }
        return false
    }

    private static func names(_ value: String) -> Bool {
        value.split(whereSeparator: { $0 == "," || $0 == " " }).contains("server:orchestrator")
    }

    /// argv of `pid` (`KERN_PROCARGS2`: argc, exec path, padding, argv…).
    public static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        // Exec path, then NUL padding.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var args: [String] = []
        while index < size, args.count < argc {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return args
    }
}
