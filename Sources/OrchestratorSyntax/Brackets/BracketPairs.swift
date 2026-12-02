import Foundation

/// Every code bracket of a text — `(` `)` `[` `]` `{` `}` outside strings
/// and comments — with its nesting depth and its partner, from one lexical
/// scan (`BracketSyntax` says what a string and a comment look like in the
/// language). Rainbow colors come from the depth, the caret's matching pair
/// from the partner (`BracketHighlighter`).
struct BracketPairs {
    /// UTF-16 offsets of the code brackets, ascending.
    private(set) var positions: [Int] = []
    /// Nesting depth (0 = outermost); -1 = no partner (unmatched).
    private(set) var depths: [Int] = []
    /// Index in `positions` of the partner, or -1.
    private(set) var partners: [Int] = []

    /// The entry at a character offset, or nil when it isn't a code bracket.
    func entry(at offset: Int) -> Int? {
        let index = lowerBound(offset)
        return index < positions.count && positions[index] == offset ? index : nil
    }

    /// The first code bracket at or after an offset, or nil.
    func next(from offset: Int) -> Int? {
        let index = lowerBound(offset)
        return index < positions.count ? positions[index] : nil
    }

    func depth(_ entry: Int) -> Int { depths[entry] }

    /// The offsets of the pair the caret touches: the bracket just before
    /// it, else the one just after it.
    func pair(atCaret caret: Int) -> (Int, Int)? {
        for offset in [caret - 1, caret] where offset >= 0 {
            if let entry = entry(at: offset), partners[entry] >= 0 {
                return (positions[entry], positions[partners[entry]])
            }
        }
        return nil
    }

    private func lowerBound(_ offset: Int) -> Int {
        var low = 0, high = positions.count
        while low < high {
            let mid = (low + high) / 2
            if positions[mid] < offset { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: Scan

    static func scan(_ text: NSString, syntax: BracketSyntax) -> BracketPairs {
        let length = text.length
        var pairs = BracketPairs()
        guard length > 0 else { return pairs }
        var buffer = [unichar](repeating: 0, count: length)
        text.getCharacters(&buffer, range: NSRange(location: 0, length: length))
        // Open brackets: (entry index, the closing character it wants).
        var stack: [(entry: Int, close: unichar)] = []
        // ASCII characters that can start a bracket, a string or a comment;
        // everything else is skipped at once.
        var interesting = [Bool](repeating: false, count: 128)
        for c in [0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D] as [unichar] { interesting[Int(c)] = true }
        for c in syntax.quotes.union(syntax.multilineQuotes).union(syntax.tripleQuotes) where c < 128 { interesting[Int(c)] = true }
        for token in syntax.lineComments + [syntax.blockComment?.open ?? []] where token.first.map({ $0 < 128 }) == true {
            interesting[Int(token[0])] = true
        }
        buffer.withUnsafeBufferPointer { chars in
            var i = 0
            func starts(_ token: [unichar], at index: Int) -> Bool {
                guard !token.isEmpty, index + token.count <= length else { return false }
                for k in 0..<token.count where chars[index + k] != token[k] { return false }
                return true
            }
            /// Past the end of a string that opened at `i` with `quote`
            /// (`count` quote characters), honoring backslash escapes.
            func skipString(from start: Int, quote: unichar, count: Int, multiline: Bool) -> Int {
                var j = start
                while j < length {
                    let c = chars[j]
                    if c == 0x5C, syntax.backslashEscapes { j += 2; continue }
                    if c == 0x0A, !multiline { return j }
                    if c == quote {
                        var run = 0
                        while run < count, j + run < length, chars[j + run] == quote { run += 1 }
                        if run == count { return j + count }
                        j += run
                        continue
                    }
                    j += 1
                }
                return length
            }
            scanning: while i < length {
                let c = chars[i]
                if c >= 128 || !interesting[Int(c)] { i += 1; continue scanning }
                switch c {
                case 0x28, 0x5B, 0x7B: // ( [ {
                    let entry = pairs.positions.count
                    pairs.positions.append(i)
                    pairs.depths.append(stack.count)
                    pairs.partners.append(-1)
                    stack.append((entry, c == 0x28 ? 0x29 : c + 2))
                    i += 1
                    continue scanning
                case 0x29, 0x5D, 0x7D: // ) ] }
                    let entry = pairs.positions.count
                    pairs.positions.append(i)
                    if let open = stack.last, open.close == c {
                        stack.removeLast()
                        pairs.depths.append(pairs.depths[open.entry])
                        pairs.partners.append(open.entry)
                        pairs.partners[open.entry] = entry
                    } else {
                        pairs.depths.append(-1)
                        pairs.partners.append(-1)
                    }
                    i += 1
                    continue scanning
                default:
                    break
                }
                for token in syntax.lineComments where starts(token, at: i) {
                    if syntax.hashNeedsWordStart, token == [0x23], i > 0 {
                        let before = chars[i - 1]
                        if before != 0x20, before != 0x09, before != 0x0A { break }
                    }
                    while i < length, chars[i] != 0x0A { i += 1 }
                    continue scanning
                }
                if let block = syntax.blockComment, starts(block.open, at: i) {
                    i += block.open.count
                    while i < length, !starts(block.close, at: i) { i += 1 }
                    i = min(i + block.close.count, length)
                    continue scanning
                }
                for quote in syntax.tripleQuotes where c == quote && starts([quote, quote, quote], at: i) {
                    i = skipString(from: i + 3, quote: quote, count: 3, multiline: true)
                    continue scanning
                }
                if syntax.multilineQuotes.contains(c) {
                    i = skipString(from: i + 1, quote: c, count: 1, multiline: true)
                    continue scanning
                }
                if syntax.quotes.contains(c) {
                    if c == 0x27, syntax.rustChars {
                        // 'a' or '\n' is a character; 'a alone is a lifetime.
                        if i + 2 < length, chars[i + 1] != 0x5C, chars[i + 2] == 0x27 { i += 3; continue scanning }
                        if i + 1 < length, chars[i + 1] == 0x5C {
                            var j = i + 2
                            while j < length, j < i + 12, chars[j] != 0x27, chars[j] != 0x0A { j += 1 }
                            if j < length, chars[j] == 0x27 { i = j + 1; continue scanning }
                        }
                        i += 1
                        continue scanning
                    }
                    i = skipString(from: i + 1, quote: c, count: 1, multiline: false)
                    continue scanning
                }
                i += 1
            }
        }
        return pairs
    }
}

/// What strings and comments look like in a language, enough to tell code
/// brackets from brackets in text. Lexical only: a JavaScript regex
/// literal with an unbalanced bracket can throw the depth off.
struct BracketSyntax: Equatable {
    var lineComments: [[unichar]] = []
    var blockComment: (open: [unichar], close: [unichar])?
    /// Single-line strings.
    var quotes: Set<unichar> = []
    /// Strings that may span lines (template literals, Go raw strings).
    var multilineQuotes: Set<unichar> = []
    /// `"""` / `'''` strings.
    var tripleQuotes: [unichar] = []
    var backslashEscapes = true
    /// `#` starts a comment only after whitespace (shell `$#`, `${#x}`).
    var hashNeedsWordStart = false
    /// `'` is a character literal or a lifetime, never a string.
    var rustChars = false

    static func == (a: BracketSyntax, b: BracketSyntax) -> Bool {
        a.lineComments == b.lineComments && a.blockComment?.open == b.blockComment?.open
            && a.blockComment?.close == b.blockComment?.close && a.quotes == b.quotes
            && a.multilineQuotes == b.multilineQuotes && a.tripleQuotes == b.tripleQuotes
            && a.backslashEscapes == b.backslashEscapes && a.hashNeedsWordStart == b.hashNeedsWordStart
            && a.rustChars == b.rustChars
    }

    /// The syntax for a language; nil = no bracket colors (prose, plain text).
    init?(_ language: SyntaxLanguage?) {
        let slash = Array("//".utf16), hash = Array("#".utf16)
        let cBlock = (Array("/*".utf16), Array("*/".utf16))
        let dq: unichar = 0x22, sq: unichar = 0x27, bt: unichar = 0x60
        guard let language else { return nil }
        switch language {
        case .javascript, .typescript, .tsx:
            lineComments = [slash]; blockComment = cBlock; quotes = [dq, sq]; multilineQuotes = [bt]
        case .json:
            lineComments = [slash]; blockComment = cBlock; quotes = [dq]
        case .css:
            blockComment = cBlock; quotes = [dq, sq]
        case .go:
            lineComments = [slash]; blockComment = cBlock; quotes = [dq, sq]; multilineQuotes = [bt]
        case .rust:
            lineComments = [slash]; blockComment = cBlock; multilineQuotes = [dq]; quotes = [sq]; rustChars = true
        case .swift:
            lineComments = [slash]; blockComment = cBlock; tripleQuotes = [dq]; quotes = [dq]
        case .python:
            lineComments = [hash]; tripleQuotes = [dq, sq]; quotes = [dq, sq]
        case .bash:
            lineComments = [hash]; quotes = [dq, sq]; hashNeedsWordStart = true
        case .dockerfile:
            lineComments = [hash]; quotes = [dq, sq]; hashNeedsWordStart = true
        case .yaml:
            lineComments = [hash]; quotes = [dq, sq]; hashNeedsWordStart = true
        case .toml:
            lineComments = [hash]; tripleQuotes = [dq, sq]; quotes = [dq, sq]
        case .sql:
            lineComments = [Array("--".utf16)]; blockComment = cBlock; quotes = [dq, sq]; backslashEscapes = false
        case .html:
            blockComment = (Array("<!--".utf16), Array("-->".utf16))
        case .markdown, .markdownInline:
            return nil
        }
    }
}
