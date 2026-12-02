import Foundation

/// CVSS v3.x base score from a vector string, per the v3.1 specification
/// §7.1 (https://www.first.org/cvss/v3.1/specification-document). v3.0
/// vectors use the same metrics and the same equations. Temporal and
/// environmental metrics in the vector are ignored.
public enum CVSS {
    /// `nil` for anything that isn't a complete v3.0/v3.1 base vector (a
    /// v4.0 vector, a v2 vector, a typo).
    public static func baseScore(vector: String) -> Double? {
        let parts = vector.split(separator: "/").map(String.init)
        guard let head = parts.first, head == "CVSS:3.1" || head == "CVSS:3.0" else { return nil }
        var m: [String: String] = [:]
        for part in parts.dropFirst() {
            let kv = part.split(separator: ":", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { return nil }
            m[kv[0]] = kv[1]
        }
        guard let av = weight(m["AV"], ["N": 0.85, "A": 0.62, "L": 0.55, "P": 0.2]),
              let ac = weight(m["AC"], ["L": 0.77, "H": 0.44]),
              let ui = weight(m["UI"], ["N": 0.85, "R": 0.62]),
              let scope = m["S"], scope == "U" || scope == "C",
              let c = weight(m["C"], cia), let i = weight(m["I"], cia), let a = weight(m["A"], cia)
        else { return nil }
        let changed = scope == "C"
        guard let pr = weight(m["PR"], changed ? ["N": 0.85, "L": 0.68, "H": 0.5] : ["N": 0.85, "L": 0.62, "H": 0.27])
        else { return nil }

        let iss = 1 - (1 - c) * (1 - i) * (1 - a)
        let impact = changed ? 7.52 * (iss - 0.029) - 3.25 * pow(iss - 0.02, 15) : 6.42 * iss
        let exploitability = 8.22 * av * ac * pr * ui
        if impact <= 0 { return 0 }
        return changed ? roundUp(min(1.08 * (impact + exploitability), 10)) : roundUp(min(impact + exploitability, 10))
    }

    private static let cia: [String: Double] = ["H": 0.56, "L": 0.22, "N": 0]

    private static func weight(_ value: String?, _ table: [String: Double]) -> Double? {
        value.flatMap { table[$0] }
    }

    /// v3.1 Appendix A: the smallest number, to one decimal, that is equal
    /// to or higher than the input, computed on integers to avoid
    /// floating-point noise.
    static func roundUp(_ x: Double) -> Double {
        let scaled = Int((x * 100_000).rounded())
        if scaled % 10_000 == 0 { return Double(scaled) / 100_000 }
        return (Double(scaled / 10_000) + 1) / 10
    }
}
