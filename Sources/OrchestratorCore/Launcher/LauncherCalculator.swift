import Foundation

/// The launcher's calculator: turns "12 * (3 + 4)", "20% of 150", "sqrt 2 ^ 3"
/// into a number. Our own parser on purpose: `NSExpression` raises an
/// Objective-C exception on text it can't read, which Swift can't catch.
///
/// Grammar: + - (lowest), * / mod and implied multiplication, ^ (right
/// to left), unary minus, a trailing % or !. A value followed by % is a
/// percentage: "150 + 20%" is 180 and "20% of 150" is 30, as on a
/// calculator. "10 % 3" (a number on both sides) is the remainder.
public enum LauncherCalculator {
    public struct Answer: Equatable, Sendable {
        public let value: Double
        /// For the row: grouped, at most ten decimals.
        public let display: String
        /// For the clipboard: no grouping.
        public let plain: String
    }

    /// Nil when `text` is not a calculation (a plain number or word
    /// isn't one) or doesn't parse to the end.
    public static func evaluate(_ text: String) -> Answer? {
        var parser = Parser(text)
        guard parser.tokens.count > 1, parser.hasOperation else { return nil }
        guard let value = parser.parseAll(), value.isFinite else { return nil }
        return Answer(value: value, display: format(value, grouped: true), plain: format(value, grouped: false))
    }

    static func format(_ value: Double, grouped: Bool) -> String {
        let rounded = (value * 1e10).rounded() / 1e10
        if abs(rounded) >= 1e15 || (rounded != 0 && abs(rounded) < 1e-9) {
            return String(format: "%.6g", value)
        }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouped
        f.groupingSeparator = ","
        f.maximumFractionDigits = 10
        f.minimumFractionDigits = 0
        return f.string(from: NSNumber(value: rounded == 0 ? 0 : rounded)) ?? String(rounded)
    }

    enum Token: Equatable {
        case number(Double)
        case op(Character)
        case open, close
        case word(String)
    }

    struct Parser {
        var tokens: [Token] = []
        var at = 0
        var failed = false

        static let functions: [String: (Double) -> Double] = [
            "sqrt": { $0.squareRoot() }, "cbrt": { cbrt($0) }, "abs": { abs($0) },
            "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) },
            "asin": { asin($0) }, "acos": { acos($0) }, "atan": { atan($0) },
            "ln": { log($0) }, "log": { log10($0) }, "log2": { log2($0) }, "exp": { exp($0) },
            "round": { $0.rounded() }, "floor": { $0.rounded(.down) }, "ceil": { $0.rounded(.up) },
        ]
        static let constants: [String: Double] = ["pi": .pi, "π": .pi, "e": M_E, "tau": 2 * .pi]

        init(_ text: String) {
            let chars = Array(text.lowercased())
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if c.isWhitespace { i += 1; continue }
                if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                    var s = ""
                    while i < chars.count, chars[i].isASCII, chars[i].isNumber || chars[i] == "." || chars[i] == "," {
                        // A comma is a thousands separator only before three digits.
                        if chars[i] == "," {
                            guard i + 3 < chars.count, chars[i + 1 ... i + 3].allSatisfy({ $0.isASCII && $0.isNumber }),
                                  i + 4 >= chars.count || !chars[i + 4].isNumber else { break }
                        } else {
                            s.append(chars[i])
                        }
                        i += 1
                    }
                    guard let v = Double(s) else { failed = true; return }
                    tokens.append(.number(v))
                    continue
                }
                if c.isLetter {
                    var s = ""
                    while i < chars.count, chars[i].isLetter || (!s.isEmpty && chars[i].isNumber) { s.append(chars[i]); i += 1 }
                    switch s {
                    case "x": tokens.append(.op("*"))
                    case "mod": tokens.append(.op("m"))
                    case "plus": tokens.append(.op("+"))
                    case "minus": tokens.append(.op("-"))
                    case "times": tokens.append(.op("*"))
                    default: tokens.append(.word(s))
                    }
                    continue
                }
                switch c {
                case "+": tokens.append(.op("+"))
                case "-", "−", "–": tokens.append(.op("-"))
                case "*", "×", "·": tokens.append(.op("*"))
                case "/", "÷", ":": tokens.append(.op("/"))
                case "^": tokens.append(.op("^"))
                case "%": tokens.append(.op("%"))
                case "!": tokens.append(.op("!"))
                case "(": tokens.append(.open)
                case ")": tokens.append(.close)
                default: failed = true; return
                }
                i += 1
            }
        }

        /// True when there is something to compute: an operator, or a
        /// function name. "42" and "pi" alone are not calculations.
        var hasOperation: Bool {
            guard !failed else { return false }
            return tokens.contains { token in
                switch token {
                case .op: return true
                case .word(let w): return Self.functions[w] != nil
                default: return false
                }
            }
        }

        var peek: Token? { at < tokens.count ? tokens[at] : nil }

        mutating func parseAll() -> Double? {
            guard !failed else { return nil }
            let v = sum()
            guard !failed, at == tokens.count else { return nil }
            return v
        }

        /// A value and whether it was written as a percentage.
        typealias Term = (value: Double, percent: Bool)

        mutating func sum() -> Double {
            var left = product()
            while let token = peek, token == .op("+") || token == .op("-") {
                at += 1
                let right = product()
                let amount = right.percent ? left.value * right.value : right.value
                left = (token == .op("+") ? left.value + amount : left.value - amount, false)
            }
            return left.value
        }

        mutating func product() -> Term {
            var left = power()
            while let token = peek, !failed {
                switch token {
                case .op("*"):
                    at += 1
                    left = (left.value * power().value, false)
                case .op("/"):
                    at += 1
                    left = (left.value / power().value, false)
                case .op("m"):
                    at += 1
                    left = (left.value.truncatingRemainder(dividingBy: power().value), false)
                case .word("of"):
                    at += 1
                    left = (left.value * power().value, false)
                case .open, .number, .word:
                    // "2(3 + 4)", "2 pi": multiplication with no sign.
                    left = (left.value * power().value, false)
                default:
                    return left
                }
            }
            return left
        }

        mutating func power() -> Term {
            let base = unary()
            if peek == .op("^") {
                at += 1
                return (pow(base.value, power().value), false)
            }
            return base
        }

        mutating func unary() -> Term {
            if peek == .op("-") { at += 1; let t = unary(); return (-t.value, t.percent) }
            if peek == .op("+") { at += 1; return unary() }
            return postfix()
        }

        mutating func postfix() -> Term {
            var term: Term = (atom(), false)
            while let token = peek, !failed {
                if token == .op("!") {
                    at += 1
                    let n = term.value
                    guard n >= 0, n <= 170, n == n.rounded() else { failed = true; return term }
                    term = (n == 0 ? 1 : (1 ... Int(n)).reduce(1.0) { $0 * Double($1) }, false)
                } else if token == .op("%") {
                    // A number right after it makes it the remainder.
                    let next = at + 1 < tokens.count ? tokens[at + 1] : nil
                    switch next {
                    case .number, .open:
                        at += 1
                        return (term.value.truncatingRemainder(dividingBy: power().value), false)
                    case .word(let w) where w != "of":
                        at += 1
                        return (term.value.truncatingRemainder(dividingBy: power().value), false)
                    default:
                        at += 1
                        term = (term.value / 100, true)
                    }
                } else {
                    break
                }
            }
            return term
        }

        mutating func atom() -> Double {
            guard let token = peek else { failed = true; return 0 }
            at += 1
            switch token {
            case .number(let v):
                return v
            case .open:
                let v = sum()
                if peek == .close { at += 1 } else if peek != nil { failed = true }
                return v
            case .word(let w):
                if let f = Self.functions[w] { return f(unary().value) }
                if let c = Self.constants[w] { return c }
                failed = true
                return 0
            default:
                failed = true
                return 0
            }
        }
    }
}
