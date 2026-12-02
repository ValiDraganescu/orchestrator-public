import Foundation

/// The files on disk the player works from: one folder's audio, in the
/// file tree's order (folders aside, names compared case-insensitively),
/// for the file viewer's auto-advance; and everything playable under a
/// folder (audio and video), grouped by the folder each file sits in, for
/// adding it to the playlist.
public enum AudioFolder {
    /// Every audio file beside `path` (itself included), sorted.
    public static func tracks(inFolderOf path: String) -> [String] {
        tracks(in: (path as NSString).deletingLastPathComponent)
    }

    /// The audio files directly in `folder` (with `video`, the video files
    /// too), sorted.
    public static func tracks(in folder: String, video: Bool = false) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        return names
            .filter { video ? FileKind.of(path: $0).isPlayable : FileKind.of(path: $0) == .audio }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { (folder as NSString).appendingPathComponent($0) }
            .filter(isFile)
    }

    /// The track `offset` places after `path` in its folder (negative for
    /// before); nil past either end, or when `path` isn't an audio file there.
    public static func track(after path: String, offset: Int = 1) -> String? {
        let tracks = tracks(inFolderOf: path)
        guard let index = tracks.firstIndex(of: path), tracks.indices.contains(index + offset) else { return nil }
        return tracks[index + offset]
    }

    /// `folder` and every folder under it that holds audio or video, each
    /// with its own tracks, in tree order (a folder before its subfolders, subfolders
    /// by name). Hidden folders and packages (`.app`, `.bundle`) are skipped.
    public static func folders(under folder: String) -> [(folder: String, tracks: [String])] {
        var out: [(String, [String])] = []
        let own = tracks(in: folder, video: true)
        if !own.isEmpty { out.append((folder, own)) }
        let url = URL(fileURLWithPath: folder)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys) else { return out }
        let subfolders = entries
            .filter { entry in
                let values = try? entry.resourceValues(forKeys: Set(keys))
                return values?.isDirectory == true && values?.isPackage != true && values?.isHidden != true
            }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        // Joined onto `folder` as given: the URL's path resolves symlinks
        // (`/var` → `/private/var`) and would no longer match the tree's.
        for subfolder in subfolders { out += folders(under: (folder as NSString).appendingPathComponent(subfolder.lastPathComponent)) }
        return out
    }

    private static func isFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }
}
