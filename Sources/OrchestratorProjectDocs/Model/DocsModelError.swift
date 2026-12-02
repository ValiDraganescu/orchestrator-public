import Foundation

/// What the docs model refuses, worded for the operator and for an agent reading a tool error.
public enum DocsModelError: Error, Equatable, Sendable, LocalizedError {
    /// A feature id that isn't kebab-case (`a-z`, `0-9`, `-`), so it can't name a folder.
    case invalidFeatureID(String)
    /// No `features/<id>/` folder.
    case noFeature(String)
    /// No comment with this id on the feature.
    case noComment(feature: String, id: String)
    case emptyBody
    /// A new comment longer than `CommentStore.maxBody`.
    case bodyTooLong
    /// A knowledge slug that isn't kebab-case.
    case invalidSlug(String)
    /// `knowledge/<slug>.md` exists already.
    case documentExists(String)
    /// A new knowledge document needs a title, a summary and an area.
    case missingField(String)
    /// The bundled feature template is not in the app.
    case templateMissing

    public var errorDescription: String? {
        switch self {
        case .invalidFeatureID(let id): return "\"\(id)\" is not a feature id: use kebab-case (a-z, 0-9 and -)."
        case .noFeature(let id): return "No feature folder named \(id)."
        case .noComment(let feature, let id): return "No comment \(id) on \(feature)."
        case .emptyBody: return "The text is empty."
        case .bodyTooLong: return "The comment is longer than \(CommentStore.maxBody) characters."
        case .invalidSlug(let slug): return "\"\(slug)\" is not a slug: use kebab-case (a-z, 0-9 and -)."
        case .documentExists(let slug): return "knowledge/\(slug).md exists already; update it instead."
        case .missingField(let name): return "A new document needs a \(name)."
        case .templateMissing: return "The feature template is missing from the app bundle."
        }
    }
}
