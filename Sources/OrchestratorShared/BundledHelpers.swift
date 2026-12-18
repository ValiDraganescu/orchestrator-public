import Foundation

/// The command-line tools the app ships in `Contents/Helpers/bin`: ffmpeg,
/// ffprobe and uv (`scripts/build-helpers.sh`;
/// docs/architecture/bundled-tooling.md → Helpers). Found from the running
/// executable, so the app and `orc` (both in `Contents/MacOS`) find the same
/// folder. Nil when run outside a bundle (`swift run`): callers fall back to
/// the login shell's PATH.
public enum BundledHelpers {
    /// `<App>.app/Contents/Helpers/bin`, when it exists.
    public static let directory: String? = {
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let contents = exe.deletingLastPathComponent().deletingLastPathComponent()
        let bin = contents.appendingPathComponent("Helpers/bin", isDirectory: true).path
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: bin, isDirectory: &isDir) && isDir.boolValue ? bin : nil
    }()

    /// The shipped `name` (`ffmpeg`, `ffprobe`, `uv`), when it is there and runnable.
    public static func path(_ name: String) -> String? {
        guard let directory else { return nil }
        let path = (directory as NSString).appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// `PATH` with the helpers first, for a tool or a terminal that runs them by name.
    public static func prepending(to path: String?) -> String {
        let rest = path ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        guard let directory else { return rest }
        let parts = rest.split(separator: ":").map(String.init).filter { $0 != directory }
        return ([directory] + parts).joined(separator: ":")
    }
}
