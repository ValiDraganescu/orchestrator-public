import Foundation

/// Where each line starts in a text, in UTF-16 offsets (LSP's default
/// position encoding), kept up to date edit by edit, so an edit's range can
/// be given in the previous text's lines without keeping that text.
struct LineIndex: Sendable {
    private(set) var starts: [Int] = [0]
    private(set) var length = 0

    init(_ text: NSString) {
        length = text.length
        starts = [0]
        guard length > 0 else { return }
        var buffer = [unichar](repeating: 0, count: length)
        text.getCharacters(&buffer, range: NSRange(location: 0, length: length))
        starts.reserveCapacity(length / 30)
        for i in 0..<length where buffer[i] == 0x0A { starts.append(i + 1) }
    }

    /// 0-based line and UTF-16 column of an offset (clamped to the text).
    func position(of offset: Int) -> (line: Int, character: Int) {
        let offset = min(max(offset, 0), length)
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return (low, offset - starts[low])
    }

    /// The offset of a line and column (clamped to the line and the text).
    func offset(line: Int, character: Int) -> Int {
        guard line >= 0 else { return 0 }
        guard line < starts.count else { return length }
        let start = starts[line]
        let end = line + 1 < starts.count ? starts[line + 1] - 1 : length
        return min(start + max(character, 0), max(end, start))
    }

    /// `range` of the previous text became `replacement`.
    mutating func apply(replacing range: NSRange, with replacement: NSString) {
        let delta = replacement.length - range.length
        let end = NSMaxRange(range)
        // Lines that started inside the replaced span are gone.
        var first = 0, last = starts.count
        var low = 0, high = starts.count
        while low < high { let mid = (low + high) / 2; if starts[mid] <= range.location { low = mid + 1 } else { high = mid } }
        first = low
        low = first; high = starts.count
        while low < high { let mid = (low + high) / 2; if starts[mid] <= end { low = mid + 1 } else { high = mid } }
        last = low
        var inserted: [Int] = []
        let count = replacement.length
        if count > 0 {
            var buffer = [unichar](repeating: 0, count: count)
            replacement.getCharacters(&buffer, range: NSRange(location: 0, length: count))
            for i in 0..<count where buffer[i] == 0x0A { inserted.append(range.location + i + 1) }
        }
        for i in last..<starts.count { starts[i] += delta }
        starts.replaceSubrange(first..<last, with: inserted)
        length += delta
    }
}
