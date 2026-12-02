import Foundation

/// One `services:` entry of a compose file.
public struct ComposeService: Hashable, Sendable {
    public var name: String
    /// `image:` when written (with `${VAR:-default}` defaults applied).
    public var image: ImageReference?
    /// The Dockerfile a `build:` points at, relative to the compose file's
    /// directory (`Dockerfile` in the context by default).
    public var buildDockerfile: String?

    public init(name: String, image: ImageReference? = nil, buildDockerfile: String? = nil) {
        self.name = name
        self.image = image
        self.buildDockerfile = buildDockerfile
    }
}

/// `compose*.y{a,}ml` / `docker-compose*`: `services.<name>.image` and
/// `services.<name>.build` (a context string, or a mapping with `context`
/// and `dockerfile`). A service with `build:` and an `image:` names what
/// it builds, not a pulled base, so only services without `build:` yield
/// an image to pull; the Dockerfile's own FROM lines cover the rest.
public enum ComposeFileParser {
    public static func parse(_ text: String) throws -> [ComposeService] {
        let roots = IndentedBlockParser.parse(text)
        guard let services = roots.first(where: { $0.key == "services" }) else { throw LockfileParseError("no services") }
        var out: [ComposeService] = []
        for service in services.children {
            var entry = ComposeService(name: service.key)
            if let build = service["build"] {
                var context = "."
                var dockerfile = "Dockerfile"
                if let inline = build.value {
                    context = ParseText.unquote(inline)
                } else {
                    if let c = build["context"]?.value { context = ParseText.unquote(c) }
                    if let d = build["dockerfile"]?.value { dockerfile = ParseText.unquote(d) }
                }
                entry.buildDockerfile = normalize(context: context, dockerfile: dockerfile)
            } else if let image = service["image"]?.value {
                let raw = DockerfileParser.substitute(ParseText.unquote(image), args: [:])
                entry.image = ImageReference.parse(raw, origin: "services.\(service.key).image")
            }
            out.append(entry)
        }
        return out
    }

    /// `./app` + `./Dockerfile.dev` → `app/Dockerfile.dev`; an absolute
    /// dockerfile path stays absolute.
    static func normalize(context: String, dockerfile: String) -> String {
        if dockerfile.hasPrefix("/") { return dockerfile }
        var parts: [String] = []
        for p in (context + "/" + dockerfile).split(separator: "/") {
            if p == "." || p.isEmpty { continue }
            if p == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(String(p))
        }
        return parts.joined(separator: "/")
    }
}
