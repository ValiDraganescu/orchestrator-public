import Foundation
import ImageIO

/// An inline image of an article: uploaded at its `[IMAGE: name]` marker.
public struct XDraftArticleImage: Codable, Equatable, Sendable {
    /// The marker name (the file stem in the markdown).
    public var name: String
    /// The markdown alt text, offered as the image's caption.
    public var alt: String
    public var media: XDraftMedia

    public init(name: String, alt: String, media: XDraftMedia) {
        self.name = name
        self.alt = alt
        self.media = media
    }
}

/// The article half of an `XDraft` (`kind == .article`). The markdown is
/// kept as given; `content` is what the converter made of it at save time,
/// so the extension loads exactly what the agent saw counted.
public struct XDraftArticle: Codable, Equatable, Sendable {
    public var markdown: String
    /// The `.md` file the agent pointed at, if any (provenance).
    public var sourcePath: String?
    /// The 5:2 header image.
    public var header: XDraftMedia?
    /// In marker order.
    public var images: [XDraftArticleImage]
    public var content: XArticleContent
    public var warnings: [String]
    /// x.com's `…/compose/articles/edit/<id>` once the extension loaded it.
    public var editURL: String?
    public var loadedAt: Date?
    public var publishedURL: String?
    public var publishedAt: Date?

    public init(markdown: String, sourcePath: String? = nil, header: XDraftMedia? = nil, images: [XDraftArticleImage] = [],
                content: XArticleContent, warnings: [String] = [], editURL: String? = nil, loadedAt: Date? = nil,
                publishedURL: String? = nil, publishedAt: Date? = nil) {
        self.markdown = markdown
        self.sourcePath = sourcePath
        self.header = header
        self.images = images
        self.content = content
        self.warnings = warnings
        self.editURL = editURL
        self.loadedAt = loadedAt
        self.publishedURL = publishedURL
        self.publishedAt = publishedAt
    }

    public var status: XDraftStatus {
        if publishedAt != nil { return .published }
        if loadedAt != nil { return .loaded }
        return .draft
    }

    public var allMedia: [XDraftMedia] { (header.map { [$0] } ?? []) + images.map(\.media) }
}

/// Where the extension says the article is. Only the extension (and the
/// popup) moves it: `loaded` when the editor holds it, `published` when
/// x.com published it or the user marked it, `draft` to start over.
public enum XArticleMark: String, Sendable, CaseIterable {
    case draft
    case loaded
    case published
}

/// Article media rules. The header is the 5:2 cover x.com recommends at
/// 2000×800; inline images follow X's post image limits (the article
/// editor's own limits are unverified).
public enum XArticleMediaRules {
    public static let headerRatio = 2.5
    public static let headerRatioTolerance = 0.03
    public static let recommendedHeader = (width: 2000, height: 800)
    public static let headerExtensions: Set<String> = ["jpg", "jpeg", "png", "webp"]
    /// Title length X enforces is unknown; past this the draft warns.
    public static let titleWarnLength = 100

    /// Pixel size of an image file, nil when it can't be read.
    public static func pixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return nil }
        return (w, h)
    }

    /// Warnings for a header that passed the file checks.
    public static func headerWarnings(_ url: URL) -> [String] {
        guard let size = pixelSize(url) else {
            return ["header image: couldn't read its pixel size; X wants 5:2 (2000×800)"]
        }
        var out: [String] = []
        let ratio = Double(size.width) / Double(size.height)
        if abs(ratio - headerRatio) / headerRatio > headerRatioTolerance {
            out.append("header image is \(size.width)×\(size.height) (\(String(format: "%.2f", ratio)):1); X wants 5:2 (2000×800) and crops the rest in its Edit media step")
        } else if size.width < recommendedHeader.width / 2 {
            out.append("header image is \(size.width)×\(size.height); X recommends 2000×800, so it may look soft")
        }
        return out
    }
}
