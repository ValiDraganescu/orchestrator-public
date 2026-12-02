import Compression
import Foundation

/// gunzip for the few compressed downloads (ALAS `updateinfo.xml.gz`):
/// the gzip header is skipped by hand and the deflate body inflated with
/// `Compression` (its ZLIB algorithm is raw deflate).
public enum Gzip {
    public static func decompress(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count >= 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return nil }
        let flags = b[3]
        var at = 10
        if flags & 0x04 != 0 {   // FEXTRA
            guard at + 2 <= b.count else { return nil }
            at += 2 + (Int(b[at]) | Int(b[at + 1]) << 8)
        }
        for bit: UInt8 in [0x08, 0x10] where flags & bit != 0 {   // FNAME, FCOMMENT: NUL-terminated
            while at < b.count, b[at] != 0 { at += 1 }
            at += 1
        }
        if flags & 0x02 != 0 { at += 2 }   // FHCRC
        guard at < b.count else { return nil }
        return inflate(Array(b[at...]))
    }

    static func inflate(_ input: [UInt8]) -> Data? {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        let chunk = 1 << 16
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var out = Data()
        return input.withUnsafeBufferPointer { src -> Data? in
            stream.pointee.src_ptr = src.baseAddress!
            stream.pointee.src_size = src.count
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(buffer, count: chunk - stream.pointee.dst_size)
                switch status {
                case COMPRESSION_STATUS_OK: continue
                case COMPRESSION_STATUS_END: return out
                default: return nil
                }
            }
        }
    }
}
