import Foundation

/// An LSP / VS Code snippet (`${1:name}`, `$0`, `${2|a,b|}`, `$TM_FILENAME`)
/// expanded to plain text and its tab stops, in UTF-16 offsets of that
/// text. Nested placeholders are kept (`${1:foo(${2:bar})}`); a variable
/// becomes its value, its default, or nothing.
struct Snippet: Equatable {
    struct Stop: Equatable {
        let index: Int
        var ranges: [NSRange]
        /// Choices for a `${n|a,b|}` stop.
        var choices: [String] = []
    }

    var text: String
    /// By index ascending, `$0` last (added at the end when missing).
    var stops: [Stop]

    var hasPlaceholders: Bool { stops.contains { $0.index != 0 } }

    static func parse(_ source: String, variables: [String: String] = [:]) -> Snippet {
        var parser = Parser(chars: Array(source.utf16), variables: variables)
        parser.parseSequence(until: nil)
        var byIndex: [Int: Stop] = [:]
        for (index, range, choices) in parser.found {
            if var stop = byIndex[index] {
                stop.ranges.append(range)
                if stop.choices.isEmpty { stop.choices = choices }
                byIndex[index] = stop
            } else {
                byIndex[index] = Stop(index: index, ranges: [range], choices: choices)
            }
        }
        let length = parser.output.count
        if byIndex[0] == nil { byIndex[0] = Stop(index: 0, ranges: [NSRange(location: length, length: 0)]) }
        let stops = byIndex.values.sorted { a, b in
            if a.index == 0 { return false }
            if b.index == 0 { return true }
            return a.index < b.index
        }
        return Snippet(text: String(utf16CodeUnits: parser.output, count: parser.output.count), stops: stops)
    }

    private struct Parser {
        let chars: [unichar]
        let variables: [String: String]
        var i = 0
        var output: [unichar] = []
        var found: [(Int, NSRange, [String])] = []

        static let dollar: unichar = 0x24, open: unichar = 0x7B, close: unichar = 0x7D
        static let backslash: unichar = 0x5C, colon: unichar = 0x3A, pipe: unichar = 0x7C, comma: unichar = 0x2C

        init(chars: [unichar], variables: [String: String]) {
            self.chars = chars
            self.variables = variables
        }

        /// Text and elements up to an unescaped `terminator` (consumed).
        mutating func parseSequence(until terminator: unichar?) {
            while i < chars.count {
                let c = chars[i]
                if let terminator, c == terminator { i += 1; return }
                if c == Self.backslash, i + 1 < chars.count,
                   [Self.dollar, Self.close, Self.backslash].contains(chars[i + 1]) {
                    output.append(chars[i + 1])
                    i += 2
                    continue
                }
                if c == Self.dollar, parseElement() { continue }
                output.append(c)
                i += 1
            }
        }

        private func isDigit(_ c: unichar) -> Bool { c >= 0x30 && c <= 0x39 }
        private func isNameStart(_ c: unichar) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F }

        private mutating func readInt() -> Int? {
            var value = 0, read = false
            while i < chars.count, isDigit(chars[i]) { value = value * 10 + Int(chars[i] - 0x30); i += 1; read = true }
            return read ? value : nil
        }

        private mutating func readName() -> String? {
            guard i < chars.count, isNameStart(chars[i]) else { return nil }
            let start = i
            while i < chars.count, isNameStart(chars[i]) || isDigit(chars[i]) { i += 1 }
            return String(utf16CodeUnits: Array(chars[start..<i]), count: i - start)
        }

        /// At a `$`: an element, consumed, or false (a literal `$`).
        private mutating func parseElement() -> Bool {
            let save = i
            i += 1
            guard i < chars.count else { i = save; return false }
            if let index = readInt() {
                found.append((index, NSRange(location: output.count, length: 0), []))
                return true
            }
            if let name = readName() {
                insertVariable(name, defaultText: nil)
                return true
            }
            guard chars[i] == Self.open else { i = save; return false }
            i += 1
            if let index = readInt() {
                let start = output.count
                if i < chars.count, chars[i] == Self.close {
                    i += 1
                    found.append((index, NSRange(location: start, length: 0), []))
                    return true
                }
                if i < chars.count, chars[i] == Self.colon {
                    i += 1
                    parseSequence(until: Self.close)
                    found.append((index, NSRange(location: start, length: output.count - start), []))
                    return true
                }
                if i < chars.count, chars[i] == Self.pipe {
                    i += 1
                    var choices: [String] = []
                    var current: [unichar] = []
                    while i < chars.count {
                        let c = chars[i]
                        if c == Self.backslash, i + 1 < chars.count { current.append(chars[i + 1]); i += 2; continue }
                        if c == Self.comma { choices.append(String(utf16CodeUnits: current, count: current.count)); current = []; i += 1; continue }
                        if c == Self.pipe, i + 1 < chars.count, chars[i + 1] == Self.close {
                            choices.append(String(utf16CodeUnits: current, count: current.count))
                            i += 2
                            break
                        }
                        current.append(c)
                        i += 1
                    }
                    let first = Array((choices.first ?? "").utf16)
                    output.append(contentsOf: first)
                    found.append((index, NSRange(location: start, length: first.count), choices))
                    return true
                }
                i = save
                return false
            }
            if let name = readName() {
                if i < chars.count, chars[i] == Self.close {
                    i += 1
                    insertVariable(name, defaultText: nil)
                    return true
                }
                if i < chars.count, chars[i] == Self.colon {
                    i += 1
                    let start = output.count
                    parseSequence(until: Self.close)
                    let defaultText = String(utf16CodeUnits: Array(output[start...]), count: output.count - start)
                    output.removeSubrange(start...)
                    insertVariable(name, defaultText: defaultText)
                    return true
                }
                // A transform (`${name/re/fmt/}`): skip to its brace.
                var depth = 1
                while i < chars.count, depth > 0 {
                    if chars[i] == Self.open { depth += 1 } else if chars[i] == Self.close { depth -= 1 }
                    i += 1
                }
                insertVariable(name, defaultText: nil)
                return true
            }
            i = save
            return false
        }

        private mutating func insertVariable(_ name: String, defaultText: String?) {
            let value = variables[name] ?? defaultText ?? ""
            output.append(contentsOf: Array(value.utf16))
        }
    }

    /// The variables a snippet in a file can use.
    static func variables(path: String?, selection: String = "") -> [String: String] {
        var values: [String: String] = ["TM_SELECTED_TEXT": selection, "SELECTION": selection]
        if let path {
            let name = (path as NSString).lastPathComponent
            values["TM_FILENAME"] = name
            values["TM_FILENAME_BASE"] = (name as NSString).deletingPathExtension
            values["TM_FILEPATH"] = path
            values["TM_DIRECTORY"] = (path as NSString).deletingLastPathComponent
        }
        let now = Date()
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        values["CURRENT_YEAR"] = String(parts.year ?? 0)
        values["CURRENT_MONTH"] = String(format: "%02d", parts.month ?? 0)
        values["CURRENT_DATE"] = String(format: "%02d", parts.day ?? 0)
        values["CURRENT_HOUR"] = String(format: "%02d", parts.hour ?? 0)
        values["CURRENT_MINUTE"] = String(format: "%02d", parts.minute ?? 0)
        values["CURRENT_SECOND"] = String(format: "%02d", parts.second ?? 0)
        values["UUID"] = UUID().uuidString.lowercased()
        return values
    }
}
