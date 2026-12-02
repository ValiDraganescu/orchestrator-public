import Foundation

/// What an agent needs to FORMAT an X Article for `x_create_article_draft`:
/// the markdown dialect Orchestrator's converter reads, what the x.com
/// editor can show, what gets dropped, and the image rules. Served by the
/// `x_article_format` MCP tool (in `orc`, no app round trip) and quoted in
/// `OrchestratorCore/XDrafts/CLAUDE.md`. Keep it in step with
/// `XArticleConverter`.
public enum XArticleFormatSpec {
    public static let text = """
    # X Article format (x_create_article_draft)

    Write the article as one markdown file. Orchestrator turns it into the x.com article editor's own content, and the user loads it from the amber "Orchestrator drafts" button on x.com/compose/articles. This covers formatting only, not what to write.

    ## File layout
    - `# Title` on the first heading line is the article title. The `title` argument overrides it. Without either, the draft is refused.
    - `>` lines (and blank lines) right under the title are a note to yourself and are left out of the body. To open the body with a quote, put a paragraph first.
    - Everything from the first `<!--` to the end of the file is left out, so keep sources and notes in an HTML comment at the end.
    - Title length: X's limit is unverified. Keep it under about 100 characters.

    ## Blocks the editor shows (converted)
    | Markdown | Editor block |
    |---|---|
    | paragraph lines (joined with spaces up to a blank line) | Body paragraph |
    | `## Heading` | Heading (header-two) |
    | `- item`, `* item`, `+ item` (no indent) | Bulleted list |
    | `1. item` (no indent) | Numbered list |
    | `> quote` (one block per line) | Quote |
    | ```` ```lang ```` … ```` ``` ```` fenced code, language one word (bash, cpp, json, …) | Code block (MARKDOWN atomic block) |
    | `\\| a \\| b \\|` table, consecutive lines starting with `\\|`, header row + `\\|---\\|` row | Table (MARKDOWN atomic block) |
    | `$$ … $$` on its own lines | LaTeX (MARKDOWN atomic block; UNVERIFIED shape, check Preview) |
    | `![caption](path/name.jpg)` alone on its line | Inline image, uploaded at that spot; the alt text is offered as its caption (caption fill UNVERIFIED) |

    Inline: `**bold**` is the only inline style that converts (X stores it as `Bold`).

    ## Flattened or dropped (reported as warnings)
    - Inline code: the backticks go and the text stays, unstyled. The editor has no inline code, so write names like build_release.sh so they read as plain text.
    - `*italic*`, `_italic_` and `~~strike~~`: the markers are removed (editor support UNVERIFIED).
    - `[text](url)` becomes `text (url)`. The editor's link entity is UNVERIFIED. A bare URL stays as written.
    - `### …` and deeper headings become a bold paragraph (the editor's Subheading block type is UNVERIFIED).
    - A second `# ` heading becomes `## `.
    - `---`, `***` and `___` dividers are dropped. Add one in the editor with Insert → Divider.
    - Indented (nested) list items are flattened to the top level. The editor has no nesting.
    - Inline HTML stays as literal text.
    - Not available from markdown: embedded posts, GIF search, video, several photos in one media block (the editor's Media takes up to 4). Add them by hand in the editor (Insert → Posts / GIF / Media).

    ## Refused (errors; fix and call again)
    - An image inside a paragraph, or text after an image on its line.
    - An inline image that isn't jpg, jpeg, png, gif or webp, or is missing, empty or over the size limit.
    - Two inline images with the same file name (the name marks where it goes).
    - A code fence or `$$` block that is never closed, or a fence language that isn't one word.
    - An empty body, or no title.

    ## Images
    - Header image (`header_image`): the 5:2 cover above the title. X recommends 2000×800. jpg, png or webp, ≤5 MB. A different ratio is accepted with a warning, and x.com crops it in its "Edit media" step. Optional, but X weights it for opens.
    - Inline images: one per `![…](…)` line, jpg/png/webp ≤5 MB or gif ≤15 MB (X's post limits; the article-specific limits are UNVERIFIED). 1600 px wide reads well. Relative paths resolve against the markdown file's folder (with `markdown_path`), else your working directory.
    - Files are copied into Orchestrator's drafts library when you save, so moving the source files afterwards is fine.

    ## What you get back
    The draft id (`xd_…`), the block count by type, the MARKDOWN entity count (code blocks + tables + LaTeX), the image markers, and every warning. After loading, the extension checks the editor against these counts.
    """
}
