import Foundation

// What one "Post review" sends to GitHub, built from the draft: the
// effective verdict as the review event, the posted summary as the body,
// every included finding anchored at `path:line` inside a changed file as
// an inline comment (RIGHT side of the head), and every other included
// finding appended to the body under "Outside the diff" as
// `path:line — text`. Pure; `PullRequestStore.postReview` runs it.

public struct ReviewPostPayload: Hashable, Sendable {
    public var event: String
    public var body: String
    public var comments: [ReviewComment]
    /// Findings that went into the body instead of a comment.
    public var outsideDiff: [Finding]

    public static let outsideHeading = "### Outside the diff"

    public static func build(review: ReviewRecord, findings: [Finding], changedPaths: Set<String>) -> ReviewPostPayload {
        var comments: [ReviewComment] = []
        var outside: [Finding] = []
        for f in findings where f.included {
            if let path = f.path, let line = f.line, line > 0, changedPaths.contains(path) {
                comments.append(ReviewComment(path: path, line: line, body: f.postedBody))
            } else {
                outside.append(f)
            }
        }
        var body = review.postedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !outside.isEmpty {
            var section = [outsideHeading, ""]
            for f in outside {
                let text = f.postedBody.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = "**\(f.severity.label)**"
                if let loc = f.location {
                    section.append("- \(label) `\(loc)` — \(text)")
                } else {
                    section.append("- \(label) \(f.title) — \(text)")
                }
            }
            body = body.isEmpty ? section.joined(separator: "\n") : body + "\n\n" + section.joined(separator: "\n")
        }
        return ReviewPostPayload(event: review.effectiveVerdict.gitHubEvent, body: body, comments: comments, outsideDiff: outside)
    }

    /// The same review with every inline comment folded into the body — the
    /// retry when GitHub refuses an anchor (422: line not part of the diff).
    public func foldingCommentsIntoBody(findings: [Finding]) -> ReviewPostPayload {
        var all = outsideDiff
        let anchored = Set(comments.map { "\($0.path):\($0.line)" })
        for f in findings where f.included && !all.contains(where: { $0.id == f.id }) {
            if let loc = f.location, anchored.contains(loc) { all.append(f) }
        }
        var copy = self
        copy.comments = []
        copy.outsideDiff = all
        var body = copy.body
        if let r = body.range(of: Self.outsideHeading) { body = String(body[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines) }
        var section = [Self.outsideHeading, ""]
        for f in all {
            let text = f.postedBody.trimmingCharacters(in: .whitespacesAndNewlines)
            if let loc = f.location { section.append("- **\(f.severity.label)** `\(loc)` — \(text)") }
            else { section.append("- **\(f.severity.label)** \(f.title) — \(text)") }
        }
        if !all.isEmpty { body = body.isEmpty ? section.joined(separator: "\n") : body + "\n\n" + section.joined(separator: "\n") }
        copy.body = body
        return copy
    }
}
