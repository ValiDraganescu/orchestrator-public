import Foundation

/// Where age reads bytes from. `read` returns up to `count` bytes; empty
/// means the end.
public protocol AgeInput {
    mutating func read(upTo count: Int) throws -> Data
}

/// Where age writes bytes to.
public protocol AgeOutput {
    mutating func write(_ data: Data) throws
}

/// Bytes in memory as an input.
public struct AgeDataInput: AgeInput {
    private let data: Data
    private var offset: Int

    public init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    public mutating func read(upTo count: Int) throws -> Data {
        let end = min(data.endIndex, offset + count)
        defer { offset = end }
        return data.subdata(in: offset..<end)
    }
}

/// Bytes collected in memory (decrypting for the in-app viewer).
public struct AgeDataOutput: AgeOutput {
    public private(set) var data = Data()
    public init() {}
    public mutating func write(_ chunk: Data) throws { data.append(chunk) }
}

/// A file as an input.
public struct AgeFileInput: AgeInput {
    let handle: FileHandle
    public init(_ handle: FileHandle) { self.handle = handle }
    public mutating func read(upTo count: Int) throws -> Data {
        try handle.read(upToCount: count) ?? Data()
    }
}

/// A file as an output.
public struct AgeFileOutput: AgeOutput {
    let handle: FileHandle
    public init(_ handle: FileHandle) { self.handle = handle }
    public mutating func write(_ data: Data) throws { try handle.write(contentsOf: data) }
}

/// Buffered reading on top of an `AgeInput`: header lines, exact counts.
struct AgeReader {
    private var input: AgeInput
    private var buffer = Data()
    private var eof = false

    init(_ input: AgeInput) { self.input = input }

    private mutating func fill(_ count: Int) throws {
        while buffer.count < count, !eof {
            let more = try input.read(upTo: max(64 * 1024, count - buffer.count))
            if more.isEmpty { eof = true } else { buffer.append(more) }
        }
    }

    /// The first `count` bytes without consuming them (fewer at the end).
    mutating func peek(_ count: Int) throws -> Data {
        try fill(count)
        return Data(buffer.prefix(count))
    }

    /// Up to `count` bytes; fewer only at the end.
    mutating func read(_ count: Int) throws -> Data {
        try fill(count)
        let out = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(out.count))
        return out
    }

    /// One line including its "\n"; nil at the end or past `limit` bytes.
    mutating func readLine(limit: Int = 4096) throws -> Data? {
        var searched = 0
        while true {
            if let nl = buffer.dropFirst(searched).firstIndex(of: 0x0A) {
                let length = nl - buffer.startIndex + 1
                return try read(length)
            }
            searched = buffer.count
            guard searched < limit, !eof else { return nil }
            try fill(buffer.count + 1)
            if buffer.count == searched { return nil }
        }
    }
}
