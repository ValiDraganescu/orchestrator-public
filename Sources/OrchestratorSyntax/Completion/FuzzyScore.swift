import Foundation

/// How well what was typed matches a completion's filter text, VS Code's
/// way: every typed character in order, the first one at the start of the
/// word or of a hump (`gSK` → `getSettingsKey`, `_k` → `api_key`); runs of
/// consecutive matches, word starts and the same case score higher. The
/// best alignment wins (dynamic programming over typed × word), and its
/// positions are returned for emphasis.
enum FuzzyScore {
    struct Match {
        let score: Int
        /// UTF-16 offsets in the word.
        let positions: [Int]
    }

    static let maxWordLength = 128

    /// nil = no match. An empty pattern matches everything with score 0.
    static func match(_ pattern: [unichar], _ word: [unichar]) -> Match? {
        let m = pattern.count
        if m == 0 { return Match(score: 0, positions: []) }
        let n = min(word.count, maxWordLength)
        guard m <= n else { return nil }
        let lowerPattern = pattern.map(lower)
        let lowerWord = word.prefix(n).map(lower)
        var starts = [Bool](repeating: false, count: n)
        for j in 0..<n { starts[j] = isWordStart(word, j) }

        // score[i][j]: best score with pattern[i] matched at word[j];
        // Int.min = impossible. back[i][j]: where pattern[i-1] matched.
        let impossible = Int.min / 4
        var score = [[Int]](repeating: [Int](repeating: impossible, count: n), count: m)
        var back = [[Int]](repeating: [Int](repeating: -1, count: n), count: m)
        for i in 0..<m {
            // Best of row i-1 over columns < j-1, and where it was.
            var bestBefore = impossible
            var bestBeforeAt = -1
            for j in i..<n {
                if i > 0, j >= 2, score[i - 1][j - 2] > bestBefore {
                    bestBefore = score[i - 1][j - 2]
                    bestBeforeAt = j - 2
                }
                guard lowerWord[j] == lowerPattern[i] else { continue }
                var gain = 1
                if word[j] == pattern[i] { gain += 1 }
                if j == 0 { gain += 8 } else if starts[j] { gain += 6 }
                if i == 0 {
                    // The first typed character starts the word or a hump.
                    guard j == 0 || starts[j] else { continue }
                    score[i][j] = gain - (j == 0 ? 0 : 2)
                    continue
                }
                var best = impossible
                var from = -1
                if j >= 1, score[i - 1][j - 1] > impossible {
                    best = score[i - 1][j - 1] + 6
                    from = j - 1
                }
                if bestBefore > impossible, bestBefore - 3 > best {
                    best = bestBefore - 3
                    from = bestBeforeAt
                }
                guard from >= 0 else { continue }
                score[i][j] = best + gain
                back[i][j] = from
            }
        }
        var end = -1
        var top = impossible
        for j in 0..<n where score[m - 1][j] > top {
            top = score[m - 1][j]
            end = j
        }
        guard end >= 0 else { return nil }
        var positions = [Int](repeating: 0, count: m)
        var j = end
        for i in stride(from: m - 1, through: 0, by: -1) {
            positions[i] = j
            j = back[i][j]
        }
        // What was typed, read as the start of the word, beats the same
        // letters scattered over humps (`ret` → reportError before
        // RTCIceTransport); the whole of it as a prefix most of all.
        var prefix = 0
        while prefix < m, positions[prefix] == prefix { prefix += 1 }
        let prefixBonus = prefix * 6 + (prefix == m ? 10 : 0)
        return Match(score: top + prefixBonus, positions: positions)
    }

    @inline(__always) static func lower(_ c: unichar) -> unichar {
        (c >= 0x41 && c <= 0x5A) ? c + 0x20 : c
    }

    private static func isUpper(_ c: unichar) -> Bool { c >= 0x41 && c <= 0x5A }
    private static func isLower(_ c: unichar) -> Bool { c >= 0x61 && c <= 0x7A }
    private static func isDigit(_ c: unichar) -> Bool { c >= 0x30 && c <= 0x39 }

    /// The start of the word or of a hump: a capital after a lower-case
    /// letter or digit, any letter after a separator (`_ - . / $ :` space).
    static func isWordStart(_ word: [unichar], _ j: Int) -> Bool {
        guard j > 0 else { return true }
        let c = word[j], before = word[j - 1]
        if isUpper(c) { return isLower(before) || isDigit(before) || !isUpper(before) }
        if isLower(c) || isDigit(c) {
            return before == 0x5F || before == 0x2D || before == 0x2E || before == 0x2F || before == 0x24
                || before == 0x3A || before == 0x20 || before == 0x40 || before == 0x23
        }
        return false
    }
}
