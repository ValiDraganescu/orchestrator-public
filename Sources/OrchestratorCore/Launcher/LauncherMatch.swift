import Foundation

/// How well a name answers what was typed, for apps, commands and files.
/// Higher is better; nil is no match. Case and accents are ignored.
///
///   start of the name      "saf"  → Safari
///   start of a word        "code" → Visual Studio Code
///   the words' initials    "vsc"  → Visual Studio Code
///   anywhere in the name   "hrom" → Google Chrome
///   letters in order       "gchr" → Google Chrome
public enum LauncherMatch {
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// `query` and `name` already folded.
    public static func score(query: String, name: String) -> Int? {
        guard !query.isEmpty else { return 0 }
        if name == query { return 1000 }
        if name.hasPrefix(query) { return 900 - min(name.count, 200) }
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { $0.hasPrefix(query) }) { return 700 - min(name.count, 200) }
        let initials = String(words.compactMap(\.first))
        if initials.hasPrefix(query) { return 650 - min(name.count, 200) }
        // Every typed word somewhere in the name: "left half" finds
        // "Left Half", "half left" too.
        let parts = query.split(separator: " ")
        if parts.count > 1, parts.allSatisfy({ name.contains($0) }) { return 600 - min(name.count, 200) }
        if name.contains(query) { return 500 - min(name.count, 200) }
        guard query.count >= 2, !query.contains(" ") else { return nil }
        // Letters in order, each gap costing a little.
        var gaps = 0
        var index = name.startIndex
        for ch in query {
            guard let found = name[index...].firstIndex(of: ch) else { return nil }
            gaps += name.distance(from: index, to: found)
            index = name.index(after: found)
        }
        return gaps > 12 ? nil : 300 - gaps * 10 - min(name.count, 100)
    }
}

/// How often each row was picked, so the usual ones come first. One small
/// dictionary in `UserDefaults` (`launcherUsage`).
public enum LauncherUsage {
    static let key = "launcherUsage"

    public static func all() -> [String: Int] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:]
    }

    public static func record(_ id: String) {
        var counts = all()
        counts[id, default: 0] += 1
        // Old one-off picks leave once the list is long.
        if counts.count > 400 {
            for (k, v) in counts where v <= 1 && k != id { counts[k] = nil }
        }
        UserDefaults.standard.set(counts, forKey: key)
    }

    /// Up to 150 points for a row picked often.
    public static func boost(_ count: Int) -> Int { min(150, count * 15) }
}
