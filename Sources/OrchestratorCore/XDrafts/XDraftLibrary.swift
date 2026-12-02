import Foundation

/// The drafts media library: `<App Support>/<namespace>/x-drafts/<draft id>/`.
/// Media is copied in on save so moving or deleting the agent's source
/// file never breaks a draft. Bytes leave through `readChunk` (the browser
/// extension's native-messaging path caps a message at 1 MB).
public struct XDraftLibrary: Sendable {
    public let root: URL

    /// Raw bytes per chunk. Base64 grows it by 4/3 → ~700 KB, under the
    /// 1 MB native-messaging message cap with room for the JSON envelope.
    public static let defaultChunkBytes = 512 * 1024
    public static let maxChunkBytes = 640 * 1024

    public static var defaultRoot: URL {
        Persistence.stateDirectory.appendingPathComponent("x-drafts", isDirectory: true)
    }

    public init(root: URL = XDraftLibrary.defaultRoot) {
        self.root = root
    }

    public func folder(for draftID: String) -> URL {
        root.appendingPathComponent(draftID, isDirectory: true)
    }

    public func url(draftID: String, media: XDraftMedia) -> URL {
        folder(for: draftID).appendingPathComponent(media.file)
    }

    /// Copy a validated file in under a fresh media id.
    public func importFile(_ candidate: XDraftMediaCandidate, draftID: String, mediaID: String) throws -> XDraftMedia {
        let dir = folder(for: draftID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = candidate.url.pathExtension.lowercased()
        let file = "\(mediaID).\(ext)"
        let dst = dir.appendingPathComponent(file)
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.copyItem(at: candidate.url, to: dst)
        return XDraftMedia(id: mediaID, name: candidate.url.lastPathComponent, type: candidate.type,
                           mime: candidate.mime, bytes: candidate.bytes, file: file, sourcePath: candidate.url.path)
    }

    /// Delete library files of `draftID` that `keep` no longer references.
    public func prune(draftID: String, keep: [XDraftMedia]) {
        let dir = folder(for: draftID)
        let wanted = Set(keep.map(\.file))
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where !wanted.contains(name) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    public func removeFolder(draftID: String) {
        try? FileManager.default.removeItem(at: folder(for: draftID))
    }

    public struct Chunk: Equatable, Sendable {
        public let data: Data
        public let offset: Int64
        public let total: Int64
        public var done: Bool { offset + Int64(data.count) >= total }
    }

    /// Read `length` bytes at `offset` (clamped to `maxChunkBytes`).
    public func readChunk(draftID: String, media: XDraftMedia, offset: Int64, length: Int = XDraftLibrary.defaultChunkBytes) throws -> Chunk {
        let url = url(draftID: draftID, media: media)
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch {
            throw XDraftError.storage("media file missing: \(media.file)")
        }
        defer { try? handle.close() }
        let total = (try? handle.seekToEnd()).map(Int64.init) ?? media.bytes
        guard offset >= 0, offset <= total else {
            throw XDraftError.invalid(["offset \(offset) is outside the file (\(total) bytes)"])
        }
        try handle.seek(toOffset: UInt64(offset))
        let want = max(1, min(length, Self.maxChunkBytes))
        let data = try handle.read(upToCount: want) ?? Data()
        return Chunk(data: data, offset: offset, total: total)
    }
}
