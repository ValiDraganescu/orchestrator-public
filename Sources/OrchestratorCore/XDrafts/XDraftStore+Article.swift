import Foundation

/// What an agent passes to create or edit an article draft.
public struct XArticleInput: Equatable, Sendable {
    /// Overrides the markdown's `# ` title.
    public var title: String?
    /// The article markdown inline…
    public var markdown: String?
    /// …or a `.md` file (absolute, or relative to the caller's directory).
    /// Relative image paths resolve against its folder.
    public var markdownPath: String?
    /// A path. On update: nil keeps the current header, "" removes it.
    public var headerImage: String?

    public init(title: String? = nil, markdown: String? = nil, markdownPath: String? = nil, headerImage: String? = nil) {
        self.title = title
        self.markdown = markdown
        self.markdownPath = markdownPath
        self.headerImage = headerImage
    }
}

/// Article drafts: convert the markdown, check and copy the header and
/// inline images, track draft → loaded → published.
extension XDraftStore {
    public func createArticle(_ input: XArticleInput, creator: XDraftCreator, projectRoot: String?) throws -> XDraft {
        let planned = try planArticle(input, existing: nil, projectRoot: projectRoot)
        lock.lock(); defer { lock.unlock() }
        var id = Self.newID(prefix: "xd_")
        while database.get(id) != nil { id = Self.newID(prefix: "xd_") }
        let article = try materializeArticle(planned, draftID: id, keeping: nil)
        let at = now()
        let draft = XDraft(id: id, kind: .article, title: planned.title, posts: [], maxChars: 0,
                           createdBy: creator, createdAt: at, updatedAt: at, article: article)
        do { try database.save(draft) } catch {
            library.removeFolder(draftID: id)
            throw error
        }
        return draft
    }

    /// Re-convert and replace. A loaded article goes back to `draft` (the
    /// editor holds the old body) but keeps its x.com edit link, so the
    /// user reloads into the same x.com draft. A published one only
    /// changes with `resetProgress`.
    public func updateArticle(_ id: String, _ input: XArticleInput, resetProgress: Bool, projectRoot: String?) throws -> XDraft {
        lock.lock(); defer { lock.unlock() }
        var draft = try get(id)
        guard draft.kind == .article, let existing = draft.article else {
            throw XDraftError.invalid(["\(id) is a \(draft.kind.rawValue) draft; edit it with x_update_draft"])
        }
        if existing.publishedAt != nil, !resetProgress {
            throw XDraftError.invalid(["article \(id) is published; pass reset_progress: true to edit it again"])
        }
        let planned = try planArticle(input, existing: existing, projectRoot: projectRoot)
        var article = try materializeArticle(planned, draftID: id, keeping: existing)
        article.editURL = existing.editURL
        if resetProgress { article.publishedURL = nil }
        draft.article = article
        draft.title = planned.title
        draft.updatedAt = now()
        try database.save(draft)
        library.prune(draftID: id, keep: draft.allMedia)
        return draft
    }

    /// The extension's report of where the article is.
    public func markArticle(_ id: String, _ mark: XArticleMark, url: String?) throws -> XDraft {
        lock.lock(); defer { lock.unlock() }
        var draft = try get(id)
        guard var article = draft.article else { throw XDraftError.invalid(["\(id) is not an article draft"]) }
        let link = url.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        switch mark {
        case .draft:
            article.loadedAt = nil
            article.publishedAt = nil
            article.publishedURL = nil
        case .loaded:
            article.loadedAt = now()
            article.publishedAt = nil
            article.publishedURL = nil
            if let link { article.editURL = link }
        case .published:
            if article.loadedAt == nil { article.loadedAt = now() }
            article.publishedAt = now()
            article.publishedURL = link ?? article.publishedURL
        }
        draft.article = article
        draft.updatedAt = now()
        try database.save(draft)
        return draft
    }

    // MARK: - Planning

    struct PlannedArticle {
        var title: String
        var markdown: String
        var sourcePath: String?
        var conversion: XArticleConversion
        var header: PlannedMedia?
        var images: [(ref: XArticleImageRef, media: PlannedMedia)]
        var warnings: [String]
    }

    /// Convert and check everything; every problem is reported at once.
    func planArticle(_ input: XArticleInput, existing: XDraftArticle?, projectRoot: String?) throws -> PlannedArticle {
        var problems: [String] = []
        var warnings: [String] = []
        let limits = XDraftLimits(maxChars: XDraftLimits.premiumMaxChars)

        // The markdown and the folder its image paths are relative to.
        var markdown: String
        var sourcePath: String?
        if let path = input.markdownPath?.trimmingCharacters(in: .whitespaces), !path.isEmpty {
            let url = XDraftValidator.resolve(path: path, projectRoot: projectRoot)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                throw XDraftError.invalid(["markdown_path: can't read \(url.path)"])
            }
            markdown = text
            sourcePath = url.path
        } else if let text = input.markdown, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            markdown = text
        } else if let existing {
            markdown = existing.markdown
            sourcePath = existing.sourcePath
        } else {
            throw XDraftError.invalid(["markdown or markdown_path required"])
        }
        let imageBase = sourcePath.map { ($0 as NSString).deletingLastPathComponent } ?? projectRoot

        let conversion = XArticleConverter.convert(markdown)
        problems += conversion.errors
        warnings += conversion.warnings

        let given = input.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (given?.isEmpty == false ? given : nil) ?? conversion.title ?? ""
        if title.isEmpty { problems.append("the article needs a title: a `# Title` line or the title argument") }
        if title.count > XArticleMediaRules.titleWarnLength {
            warnings.append("the title is \(title.count) characters; X's limit is unverified, keep it under about \(XArticleMediaRules.titleWarnLength)")
        }

        // Inline images.
        var images: [(XArticleImageRef, PlannedMedia)] = []
        for ref in conversion.images {
            let label = "image `\(ref.name)` (line \(ref.line))"
            var url = XDraftValidator.resolve(path: ref.path, projectRoot: imageBase)
            if !FileManager.default.fileExists(atPath: url.path), !ref.path.hasPrefix("/"), let root = projectRoot {
                let alt = XDraftValidator.resolve(path: ref.path, projectRoot: root)
                if FileManager.default.fileExists(atPath: alt.path) { url = alt }
            }
            if let keep = existing?.images.first(where: { $0.media.sourcePath == url.path && $0.media.bytes == Self.fileSize(url) }) {
                images.append((ref, .existing(keep.media)))
                continue
            }
            switch XDraftValidator.checkFile(url, limits: limits, label: label) {
            case .success(let c) where c.type == .video:
                problems.append("\(label): video isn't an inline image; add it in the editor with Insert → Media")
            case .success(let c): images.append((ref, .new(c)))
            case .failure(.invalid(let p)): problems += p
            case .failure(let e): problems.append(e.localizedDescription)
            }
        }

        // Header image.
        var header: PlannedMedia?
        if let raw = input.headerImage?.trimmingCharacters(in: .whitespaces) {
            if !raw.isEmpty {
                let url = XDraftValidator.resolve(path: raw, projectRoot: projectRoot)
                let ext = url.pathExtension.lowercased()
                if !XArticleMediaRules.headerExtensions.contains(ext) {
                    problems.append("header_image: \(url.lastPathComponent) has type .\(ext); use jpg, png or webp")
                } else {
                    switch XDraftValidator.checkFile(url, limits: limits, label: "header_image") {
                    case .success(let c):
                        header = .new(c)
                        warnings += XArticleMediaRules.headerWarnings(url)
                    case .failure(.invalid(let p)): problems += p
                    case .failure(let e): problems.append(e.localizedDescription)
                    }
                }
            }
        } else if let kept = existing?.header {
            header = .existing(kept)
        }
        if header == nil, problems.isEmpty {
            warnings.append("no header image; X recommends a 5:2 cover (2000×800) and weights it for opens")
        }

        if !problems.isEmpty { throw XDraftError.invalid(problems) }
        return PlannedArticle(title: title, markdown: markdown, sourcePath: sourcePath, conversion: conversion,
                              header: header, images: images, warnings: warnings)
    }

    /// Copy new files into the library; on failure the files this call
    /// copied are removed again.
    private func materializeArticle(_ p: PlannedArticle, draftID: String, keeping existing: XDraftArticle?) throws -> XDraftArticle {
        var copied: [URL] = []
        func take(_ m: PlannedMedia) throws -> XDraftMedia {
            switch m {
            case .existing(let e): return e
            case .new(let c):
                let media = try library.importFile(c, draftID: draftID, mediaID: Self.newID(prefix: "m_"))
                copied.append(library.url(draftID: draftID, media: media))
                return media
            }
        }
        do {
            let header = try p.header.map(take)
            let images = try p.images.map { XDraftArticleImage(name: $0.ref.name, alt: $0.ref.alt, media: try take($0.media)) }
            return XDraftArticle(markdown: p.markdown, sourcePath: p.sourcePath, header: header, images: images,
                                 content: p.conversion.content, warnings: p.warnings)
        } catch {
            for url in copied { try? FileManager.default.removeItem(at: url) }
            throw XDraftError.storage("copying media failed: \(error.localizedDescription)")
        }
    }

    static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
    }
}
