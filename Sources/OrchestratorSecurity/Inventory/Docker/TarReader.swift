import Foundation

/// Reads the one regular file out of the tar stream `docker cp … -`
/// writes (ustar / pax / GNU long names). Returns nil when the stream holds
/// no regular file (a dangling symlink, an empty archive).
enum TarReader {
    static func firstRegularFile(in data: Data) -> (name: String, contents: Data)? {
        var offset = 0
        var longName: String?
        let bytes = [UInt8](data)
        while offset + 512 <= bytes.count {
            let header = bytes[offset..<offset + 512]
            if header.allSatisfy({ $0 == 0 }) { break }
            let size = octal(header, at: offset + 124, length: 12)
            let type = header[offset + 156]
            var name = string(header, at: offset, length: 100)
            let prefix = string(header, at: offset + 345, length: 155)
            if !prefix.isEmpty { name = prefix + "/" + name }
            if let l = longName { name = l; longName = nil }
            let dataStart = offset + 512
            let dataEnd = min(bytes.count, dataStart + size)
            let padded = (size + 511) / 512 * 512
            switch type {
            case UInt8(ascii: "L"):   // GNU long name: the data is the real name
                longName = String(decoding: bytes[dataStart..<dataEnd], as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            case UInt8(ascii: "x"), UInt8(ascii: "g"):   // pax headers: may carry `path=`
                let text = String(decoding: bytes[dataStart..<dataEnd], as: UTF8.self)
                for record in text.split(separator: "\n") {
                    if let r = record.range(of: " path=") { longName = String(record[r.upperBound...]) }
                }
            case 0, UInt8(ascii: "0"), UInt8(ascii: "7"):
                // bsdtar on macOS may lead with an AppleDouble `._name` entry.
                if !(name as NSString).lastPathComponent.hasPrefix("._") {
                    return (name, Data(bytes[dataStart..<dataEnd]))
                }
            default:
                break
            }
            offset = dataStart + padded
        }
        return nil
    }

    private static func octal(_ header: ArraySlice<UInt8>, at start: Int, length: Int) -> Int {
        var value = 0
        for b in header[start..<start + length] {
            if b == 0 || b == UInt8(ascii: " ") { if value > 0 { break } else { continue } }
            guard b >= UInt8(ascii: "0"), b <= UInt8(ascii: "7") else { break }
            value = value * 8 + Int(b - UInt8(ascii: "0"))
        }
        return value
    }

    private static func string(_ header: ArraySlice<UInt8>, at start: Int, length: Int) -> String {
        let slice = header[start..<start + length]
        let end = slice.firstIndex(of: 0) ?? slice.endIndex
        return String(decoding: slice[slice.startIndex..<end], as: UTF8.self)
    }
}
