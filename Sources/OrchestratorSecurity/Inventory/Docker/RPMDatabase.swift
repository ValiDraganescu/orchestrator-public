import Foundation
import SQLite3

/// One installed RPM, read from an image's rpm database.
public struct RPMPackage: Hashable, Sendable {
    public var name: String
    public var epoch: Int?
    public var version: String
    public var release: String
    public var arch: String?
    /// `openssl-3.0.7-27.el9.src.rpm`.
    public var sourceRPM: String?

    public init(name: String, epoch: Int? = nil, version: String, release: String, arch: String? = nil, sourceRPM: String? = nil) {
        self.name = name
        self.epoch = epoch
        self.version = version
        self.release = release
        self.arch = arch
        self.sourceRPM = sourceRPM
    }

    /// `epoch:version-release`, the epoch only when it is set and not 0:
    /// the form OSV's Red Hat ranges and ALAS's fixed versions compare
    /// against (`RPMVersion` reads a missing epoch as 0).
    public var evr: String {
        let base = "\(version)-\(release)"
        guard let epoch, epoch != 0 else { return base }
        return "\(epoch):\(base)"
    }
}

/// An rpm header blob (what each rpmdb row holds, without the lead or the
/// 8-byte magic): big-endian `il` (index count), `dl` (data size), `il`
/// 16-byte entries `{tag, type, offset, count}`, then the data store.
public enum RPMHeaderParser {
    static let name: Int32 = 1000, version: Int32 = 1001, release: Int32 = 1002, epoch: Int32 = 1003
    static let arch: Int32 = 1022, sourceRPM: Int32 = 1044
    static let typeInt32: Int32 = 4, typeString: Int32 = 6, typeStringArray: Int32 = 8, typeI18N: Int32 = 9

    /// nil for a malformed blob or one without name / version / release.
    /// `gpg-pubkey` rows (imported signing keys, not packages) are nil too.
    public static func parse(_ blob: Data) -> RPMPackage? {
        let bytes = [UInt8](blob)
        guard bytes.count >= 8 else { return nil }
        let il = Int(be32(bytes, 0)), dl = Int(be32(bytes, 4))
        guard il > 0, il < 100_000, dl >= 0 else { return nil }
        let store = 8 + il * 16
        guard store + dl <= bytes.count else { return nil }
        var strings: [Int32: String] = [:]
        var ints: [Int32: Int] = [:]
        for i in 0..<il {
            let e = 8 + i * 16
            let tag = Int32(bitPattern: be32(bytes, e)), type = Int32(bitPattern: be32(bytes, e + 4))
            let offset = Int(Int32(bitPattern: be32(bytes, e + 8)))
            guard [name, version, release, epoch, arch, sourceRPM].contains(tag), offset >= 0, offset < dl else { continue }
            let at = store + offset
            switch type {
            case typeString, typeI18N, typeStringArray:
                var end = at
                while end < store + dl, bytes[end] != 0 { end += 1 }
                strings[tag] = String(decoding: bytes[at..<end], as: UTF8.self)
            case typeInt32 where at + 4 <= store + dl:
                ints[tag] = Int(Int32(bitPattern: be32(bytes, at)))
            default:
                continue
            }
        }
        guard let n = strings[name], let v = strings[version], let r = strings[release], n != "gpg-pubkey" else { return nil }
        return RPMPackage(name: n, epoch: ints[epoch], version: v, release: r, arch: strings[arch], sourceRPM: strings[sourceRPM])
    }

    static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
}

/// The rpm database as copied out of an image, and the packages in it.
/// RHEL 9, Amazon Linux 2023, Fedora: sqlite (`rpmdb.sqlite`, whose `-wal`
/// can hold the latest transaction); RHEL 8, CentOS 7, Amazon Linux 2:
/// Berkeley DB hash (`Packages`).
public enum RPMDatabase: Sendable {
    case sqlite(main: Data, wal: Data?)
    case berkeley(Data)

    public func packages() throws -> [RPMPackage] {
        switch self {
        case .sqlite(let main, let wal): return try Self.sqlitePackages(main: main, wal: wal)
        case .berkeley(let data): return try Self.berkeleyPackages(data)
        }
    }

    // MARK: sqlite

    /// Written to a private temp folder (with the WAL beside it so sqlite
    /// replays it), `SELECT blob FROM Packages`, folder removed.
    static func sqlitePackages(main: Data, wal: Data?) throws -> [RPMPackage] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orchestrator-rpmdb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("rpmdb.sqlite")
        try main.write(to: file)
        if let wal, !wal.isEmpty { try wal.write(to: dir.appendingPathComponent("rpmdb.sqlite-wal")) }

        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw LockfileParseError("rpmdb.sqlite does not open")
        }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT blob FROM Packages", -1, &st, nil) == SQLITE_OK, let st else {
            throw LockfileParseError("rpmdb.sqlite has no Packages table: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(st) }
        var out: [RPMPackage] = []
        while sqlite3_step(st) == SQLITE_ROW {
            guard let p = sqlite3_column_blob(st, 0) else { continue }
            let blob = Data(bytes: p, count: Int(sqlite3_column_bytes(st, 0)))
            if let pkg = RPMHeaderParser.parse(blob) { out.append(pkg) }
        }
        return out
    }

    // MARK: Berkeley DB

    static let hashMagic: UInt32 = 0x061561
    static let pageHash: UInt8 = 13, pageHashUnsorted: UInt8 = 2, pageOverflow: UInt8 = 7
    static let itemKeyData: UInt8 = 1, itemOffPage: UInt8 = 3

    /// A Berkeley DB hash file: the meta page gives the byte order (from the
    /// magic), the page size and the last page; every hash page's items
    /// come in key / data pairs, and each data item is the header blob,
    /// inline (`H_KEYDATA`) or in a chain of overflow pages (`H_OFFPAGE`).
    static func berkeleyPackages(_ data: Data) throws -> [RPMPackage] {
        let b = [UInt8](data)
        guard b.count >= 512 else { throw LockfileParseError("rpm Packages database is truncated") }
        let little: Bool
        if le32(b, 12) == hashMagic { little = true } else if be32(b, 12) == hashMagic { little = false } else {
            throw LockfileParseError("rpm Packages is not a Berkeley DB hash database")
        }
        let u32 = { (i: Int) -> Int in Int(little ? le32(b, i) : be32(b, i)) }
        let u16 = { (i: Int) -> Int in Int(little ? UInt16(b[i]) | UInt16(b[i + 1]) << 8 : UInt16(b[i]) << 8 | UInt16(b[i + 1])) }
        let pageSize = u32(20)
        guard pageSize >= 512, pageSize <= 65_536 else { throw LockfileParseError("rpm Packages has an odd page size \(pageSize)") }
        let pageCount = min(u32(32) + 1, b.count / pageSize)

        func overflow(from start: Int, length: Int) -> Data? {
            var out = Data()
            var page = start
            var hops = 0
            while page != 0, page < pageCount, out.count < length, hops < pageCount {
                let base = page * pageSize
                guard b[base + 25] == pageOverflow else { return nil }
                let used = u16(base + 22)
                guard 26 + used <= pageSize else { return nil }
                out.append(contentsOf: b[(base + 26)..<(base + 26 + used)])
                page = u32(base + 16)
                hops += 1
            }
            return out.count >= length ? out.prefix(length) : nil
        }

        var out: [RPMPackage] = []
        for page in 1..<max(1, pageCount) {
            let base = page * pageSize
            let type = b[base + 25]
            guard type == pageHash || type == pageHashUnsorted else { continue }
            let entries = u16(base + 20)
            guard 26 + entries * 2 <= pageSize else { continue }
            let offsets = (0..<entries).map { u16(base + 26 + $0 * 2) }
            // Odd indexes are the data items.
            for i in stride(from: 1, to: entries, by: 2) {
                let at = offsets[i]
                guard at > 0, at < pageSize else { continue }
                let item = base + at
                let blob: Data?
                switch b[item] {
                case itemOffPage:
                    guard at + 12 <= pageSize else { continue }
                    blob = overflow(from: u32(item + 4), length: u32(item + 8))
                case itemKeyData:
                    // Items fill the page from its end down: this one
                    // runs up to the key before it.
                    let end = offsets[i - 1]
                    blob = end > at + 1 && end <= pageSize ? Data(b[(item + 1)..<(base + end)]) : nil
                default:
                    blob = nil
                }
                if let blob, let pkg = RPMHeaderParser.parse(blob) { out.append(pkg) }
            }
        }
        return out
    }

    static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
    static func be32(_ b: [UInt8], _ i: Int) -> UInt32 { RPMHeaderParser.be32(b, i) }
}
