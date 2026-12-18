import Foundation

/// The free stock media libraries the video agent searches with `tools/stock`,
/// and the user's own keys for them (Settings → Video, in the Keychain).
/// The app ships no key of its own: a key in a public app would be shared,
/// with its rate limit, by everyone who has it.
///
/// The tools read the keys over the video workspace's control socket
/// (`video_stock_keys`), so a key added while an agent runs reaches its next
/// search. An environment variable of the same name wins (a terminal outside
/// the app).
public enum StockMediaKeys {
    public struct Field: Identifiable, Sendable {
        /// The environment variable the tools read, and the answer's key.
        public let id: String
        public let label: String
        public let service: Secrets.Service
        public let secret: Bool
    }

    public struct Library: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let offers: String
        public let terms: String
        public let signUp: URL
        public let fields: [Field]
    }

    public static let libraries: [Library] = [
        Library(id: "pexels", name: "Pexels", offers: "photos and videos",
                terms: "Free key. 200 searches an hour, 20,000 a month. No credit required; the video's credits name the photographer.",
                signUp: URL(string: "https://www.pexels.com/api/new/")!,
                fields: [Field(id: "PEXELS_API_KEY", label: "API key", service: .pexelsAPIKey, secret: true)]),
        Library(id: "pixabay", name: "Pixabay", offers: "photos, illustrations, vectors and videos",
                terms: "Free key. 100 searches a minute. No credit required.",
                signUp: URL(string: "https://pixabay.com/api/docs/")!,
                fields: [Field(id: "PIXABAY_API_KEY", label: "API key", service: .pixabayAPIKey, secret: true)]),
        Library(id: "coverr", name: "Coverr", offers: "videos",
                terms: "Free key. 50 requests an hour on the free plan, which asks for a \u{201C}Videos by Coverr\u{201D} credit.",
                signUp: URL(string: "https://coverr.co/developers")!,
                fields: [Field(id: "COVERR_API_KEY", label: "API key", service: .coverrAPIKey, secret: true)]),
        Library(id: "openverse", name: "Openverse", offers: "Creative Commons photos and sounds (Wikimedia, Flickr, Freesound…)",
                terms: "Works with no key, but only about 10 searches a day. Register an app (name, description, email) for more.",
                signUp: URL(string: "https://api.openverse.org/v1/#tag/auth/operation/register")!,
                fields: [Field(id: "OPENVERSE_CLIENT_ID", label: "Client ID", service: .openverseClientID, secret: false),
                         Field(id: "OPENVERSE_CLIENT_SECRET", label: "Client secret", service: .openverseClientSecret, secret: true)]),
    ]

    /// Environment name → value, for the keys that are set. Reads the
    /// Keychain: call off the main thread.
    public static func values() -> [String: String] {
        var out: [String: String] = [:]
        for field in libraries.flatMap(\.fields) {
            if let value = Secrets.get(field.service), !value.isEmpty { out[field.id] = value }
        }
        return out
    }
}
