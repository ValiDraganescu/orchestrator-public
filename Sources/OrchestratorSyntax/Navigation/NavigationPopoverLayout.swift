import AppKit

/// The navigation popover's geometry, measured from its rows: every
/// preview fits on one line in its own column and the file column lines up
/// to its right, like JetBrains' usages popup. The popover takes that size
/// up to `maxSize`; past it the list scrolls both ways. Rows have fixed
/// heights so the measured height is the drawn one.
struct NavigationPopoverLayout: Equatable {
    static let inset: CGFloat = 10
    static let gap: CGFloat = 8
    static let iconWidth: CGFloat = 14
    static let listPadding: CGFloat = 4
    private static let minWidth: CGFloat = 260

    var size: CGSize
    var contentWidth: CGFloat = 0
    var previewWidth: CGFloat = 0
    var locationWidth: CGFloat = 0
    var titleHeight: CGFloat = 0
    var headerHeight: CGFloat = 0
    var rowHeight: CGFloat = 0

    @MainActor
    init(state: NavigationPopoverModel.State, rows: [NavigationPopoverModel.Row], scale: CGFloat, maxSize: CGSize) {
        let text = NSFont.systemFont(ofSize: 12 * scale)
        switch state {
        case .searching(let name):
            let width = Self.width("Finding \(name)…", text) + 28 + 24
            size = CGSize(width: min(max(Self.minWidth, width), maxSize.width), height: Self.lineHeight(text) + 28)
            return
        case .message(let message):
            let width = Self.width(message, text) + 28
            size = CGSize(width: min(max(Self.minWidth, width), maxSize.width), height: Self.lineHeight(text) + 28)
            return
        case .result(let result):
            let mono = NSFont.monospacedSystemFont(ofSize: 12 * scale, weight: .regular)
            let monoBold = NSFont.monospacedSystemFont(ofSize: 12 * scale, weight: .bold)
            let small = NSFont.systemFont(ofSize: 11 * scale)
            let header = NSFont.systemFont(ofSize: 10 * scale, weight: .semibold)
            let title = NSFont.monospacedSystemFont(ofSize: 12 * scale, weight: .semibold)
            let tiny = NSFont.systemFont(ofSize: 10 * scale)

            var preview: CGFloat = 0
            var location: CGFloat = 0
            var headers: CGFloat = 0
            var hitCount = 0
            var headerCount = 0
            for row in rows {
                switch row.kind {
                case .header(let label):
                    headerCount += 1
                    headers = max(headers, Self.width(label, header))
                case .hit(let hit, _):
                    hitCount += 1
                    // The name is drawn bold; bold monospace is a touch wider.
                    preview = max(preview, Self.width(hit.preview, mono) + Self.width(Self.match(hit), monoBold) - Self.width(Self.match(hit), mono))
                    let parts = Self.locationParts(hit)
                    location = max(location, Self.width(parts.name, small) + (parts.folder.isEmpty ? 0 : Self.width("  " + parts.folder, small)))
                }
            }
            previewWidth = ceil(preview) + 2
            locationWidth = ceil(location) + 2
            let rowsWidth = Self.inset * 2 + Self.iconWidth + Self.gap * 2 + previewWidth + locationWidth
            let titleWidth = Self.inset * 2 + Self.width(result.name, title) + 6 + (result.isLocal ? Self.width("local", tiny) + 6 : 0)
                + 24 + Self.width(Self.stats(result), tiny)
            contentWidth = ceil(max(rowsWidth, titleWidth, headers + Self.inset * 2, Self.minWidth))

            titleHeight = ceil(Self.lineHeight(title) + 14)
            headerHeight = ceil(Self.lineHeight(header) + 11)
            rowHeight = ceil(max(Self.lineHeight(mono), Self.lineHeight(small)) + 6)
            let listHeight = CGFloat(headerCount) * headerHeight + CGFloat(hitCount) * rowHeight + Self.listPadding * 2
            // A horizontal scroller needs room under the last row.
            let scrolls = contentWidth > maxSize.width
            let height = titleHeight + 1 + listHeight + (scrolls ? 14 : 0)
            size = CGSize(width: min(contentWidth, maxSize.width), height: min(ceil(height), maxSize.height))
        }
    }

    /// The title bar's right side.
    static func stats(_ result: NavigationResult) -> String {
        result.isLocal ? "this file" : "\(result.filesSearched) files · \(result.milliseconds) ms"
    }

    /// "file.ts:12" and the folder it's in (relative to the checkout).
    static func locationParts(_ hit: NavigationHit) -> (name: String, folder: String) {
        let path = hit.relativePath as NSString
        return ("\(path.lastPathComponent):\(hit.line)", path.deletingLastPathComponent)
    }

    private static func match(_ hit: NavigationHit) -> String {
        let ns = hit.preview as NSString
        guard hit.previewMatch.location != NSNotFound, NSMaxRange(hit.previewMatch) <= ns.length else { return "" }
        return ns.substring(with: hit.previewMatch)
    }

    private static func width(_ string: String, _ font: NSFont) -> CGFloat {
        (string as NSString).size(withAttributes: [.font: font]).width
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }
}
