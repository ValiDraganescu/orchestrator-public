import Foundation

/// What the agent offers the user to pick from: stock pictures, videos or sounds, or effects from the local
/// library, written by `tools/stock propose` and `tools/sfx propose` to `cache/proposals/<video>.json`
/// (`lib.propose`). The tab shows them as cards; a pick is typed into the agent's prompt, so the agent, not
/// the tab, brings it into the video.
struct VideoProposal: Decodable, Equatable {
    struct Item: Decodable, Equatable, Identifiable {
        let n: Int
        let ref: String
        /// `picture`, `video` or `sound`.
        let kind: String
        let title: String?
        let by: String?
        let library: String?
        let licence: String?
        let creditRequired: Bool?
        let width: Int?
        let height: Int?
        let duration: Double?
        let page: String?
        /// A local file: the thumbnail, or the sound itself.
        let preview: String?

        var id: Int { n }
        var isSound: Bool { kind == "sound" }

        enum CodingKeys: String, CodingKey {
            case n, ref, kind, title, by, library, licence, width, height, duration, page, preview
            case creditRequired = "credit_required"
        }

        /// "4000×3000 · 12 s · Pexels · CC BY 4.0, credit required"
        var details: String {
            var parts: [String] = []
            if let width, let height { parts.append("\(width)×\(height)") }
            if let duration { parts.append(duration < 10 ? String(format: "%.1f s", duration) : "\(Int(duration.rounded())) s") }
            if let library, !library.isEmpty { parts.append(library) }
            if let licence, !licence.isEmpty { parts.append(licence + (creditRequired == true ? ", credit required" : "")) }
            return parts.joined(separator: " · ")
        }

        var name: String {
            let t = (title ?? "").trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? ref : t
        }

        /// What a pick types into the agent's prompt.
        var choice: String { "Use proposal \(n) (\(ref), “\(name)”). " }
    }

    let video: String
    let made: Double
    let note: String?
    let items: [Item]

    static func load(_ path: String) -> VideoProposal? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode(VideoProposal.self, from: data)
    }
}
