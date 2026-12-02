import CoreGraphics
import Foundation

/// One laid-out rectangle: a node, where it sits, and how far below the zoom
/// root it is. Value type — the layout is a snapshot, recomputed whenever the
/// tree or the canvas size changes.
public struct TreemapTile: Equatable {

    public let node: TreemapNode

    public let rect: CGRect

    /// 0 for the zoom root, 1 for its children, 2 for its grandchildren.
    public let depth: Int

    public init(node: TreemapNode, rect: CGRect, depth: Int) {
        self.node = node
        self.rect = rect
        self.depth = depth
    }
}

/// The geometry constants the layout works in. Everything the canvas needs to
/// draw a tile that agrees with where the layout put it lives here, so the two
/// can never drift apart.
public struct TreemapLayoutStyle: Equatable {

    /// Inset applied to a folder's rect before its children are packed into it.
    public var padding: CGFloat = 8

    /// Band reserved at the top of a depth ≥ 1 folder for its title.
    public var titleHeight: CGFloat = 24

    /// How many levels below the zoom root are drawn. 2 = children and
    /// grandchildren; deeper nodes are simply not laid out.
    public var maxDepth: Int = 2

    /// Inset the canvas applies when stroking a tile, so adjacent tiles show a
    /// gap rather than a shared edge.
    public var tileInset: CGFloat = 2

    public var cornerRadius: CGFloat = 6

    public init(
        padding: CGFloat = 8,
        titleHeight: CGFloat = 24,
        maxDepth: Int = 2,
        tileInset: CGFloat = 2,
        cornerRadius: CGFloat = 6
    ) {
        self.padding = padding
        self.titleHeight = titleHeight
        self.maxDepth = maxDepth
        self.tileInset = tileInset
        self.cornerRadius = cornerRadius
    }

    public static let standard = TreemapLayoutStyle()
}

/// What a tile has room to say.
public enum LabelFit: Equatable {
    case none
    case titleOnly
    case titleAndSubtitle
}

/// Squarified treemap layout (Bruls, Huizing, van Wijk) plus the label and
/// number formatting the canvas draws with.
///
/// Pure Foundation + CoreGraphics on purpose: no AppKit, no SwiftUI, so every
/// rule below — proportionality, containment, the depth cut-off, what fits in
/// a tile — is unit-testable without a window.
public enum TreemapLayout {

    // MARK: - Layout

    /// Lay `root` out inside `rect`, in preorder: the depth-0 tile for the
    /// zoom root first, then its subtree.
    ///
    /// Children with `lines == 0` are skipped entirely — they have no area, so
    /// a tile for them would be degenerate (this is what keeps binary files
    /// and empty files off the canvas). The walk stops at `style.maxDepth`.
    public static func layout(
        root: TreemapNode,
        in rect: CGRect,
        style: TreemapLayoutStyle = .standard
    ) -> [TreemapTile] {
        var tiles: [TreemapTile] = []
        place(root, rect, 0, style, &tiles)
        return tiles
    }

    private static func place(
        _ node: TreemapNode,
        _ rect: CGRect,
        _ depth: Int,
        _ style: TreemapLayoutStyle,
        _ tiles: inout [TreemapTile]
    ) {
        tiles.append(TreemapTile(node: node, rect: rect, depth: depth))
        guard node.isDir, depth < style.maxDepth else { return }

        var inner = rect.insetBy(dx: style.padding, dy: style.padding)
        // The title band is only worth taking from a folder tall enough to
        // keep a usable body underneath it; below that the name is dropped in
        // favour of showing the children.
        if depth > 0, inner.height > style.titleHeight * 2 {
            inner.origin.y += style.titleHeight
            inner.size.height -= style.titleHeight
        }
        guard inner.width > 2, inner.height > 2 else { return }

        let kids = node.children.filter { $0.lines > 0 }
        for (child, childRect) in squarify(kids, in: inner) {
            place(child, childRect, depth + 1, style, &tiles)
        }
    }

    /// Pack `items` into `rect` with areas proportional to their line counts,
    /// preferring near-square tiles. Items are taken in the order given — the
    /// scanner already sorts children by lines descending, which is the order
    /// the algorithm assumes.
    public static func squarify(_ items: [TreemapNode], in rect: CGRect) -> [(TreemapNode, CGRect)] {
        let total = items.reduce(0.0) { $0 + Double($1.lines) }
        guard total > 0, rect.width > 0, rect.height > 0 else { return [] }

        let scale = Double(rect.width * rect.height) / total
        let areas = items.map { Double($0.lines) * scale }
        var result: [(TreemapNode, CGRect)] = []
        var remaining = rect
        var row: [Int] = []

        /// Worst aspect ratio in a row laid along a side of length `side`.
        func worst(_ row: [Int], _ side: Double) -> Double {
            let sum = row.reduce(0.0) { $0 + areas[$1] }
            guard sum > 0, side > 0,
                  let largest = row.map({ areas[$0] }).max(),
                  let smallest = row.map({ areas[$0] }).min(),
                  smallest > 0
            else { return .infinity }
            return max(side * side * largest / (sum * sum), sum * sum / (side * side * smallest))
        }

        /// Commit a finished row against the short side of `remaining`, then
        /// shrink `remaining` by the strip the row consumed.
        func layoutRow(_ row: [Int]) {
            let sum = row.reduce(0.0) { $0 + areas[$1] }
            if remaining.width >= remaining.height {
                let columnWidth = CGFloat(sum / Double(remaining.height))
                guard columnWidth > 0 else { return }
                var y = remaining.minY
                for index in row {
                    let height = CGFloat(areas[index] / Double(columnWidth))
                    result.append((items[index], CGRect(
                        x: remaining.minX, y: y, width: columnWidth, height: height)))
                    y += height
                }
                remaining.origin.x += columnWidth
                remaining.size.width -= columnWidth
            } else {
                let rowHeight = CGFloat(sum / Double(remaining.width))
                guard rowHeight > 0 else { return }
                var x = remaining.minX
                for index in row {
                    let width = CGFloat(areas[index] / Double(rowHeight))
                    result.append((items[index], CGRect(
                        x: x, y: remaining.minY, width: width, height: rowHeight)))
                    x += width
                }
                remaining.origin.y += rowHeight
                remaining.size.height -= rowHeight
            }
        }

        var i = 0
        while i < items.count {
            guard remaining.width > 0.5, remaining.height > 0.5 else { break }
            let side = Double(min(remaining.width, remaining.height))
            if row.isEmpty || worst(row + [i], side) <= worst(row, side) {
                row.append(i)
                i += 1
            } else {
                layoutRow(row)
                row = []
            }
        }
        if !row.isEmpty { layoutRow(row) }
        return result
    }

    // MARK: - Hit testing

    /// The deepest tile containing `p`. Tiles come out of `layout` in preorder,
    /// so the last one that contains the point is the deepest.
    public static func deepestTile(_ tiles: [TreemapTile], at p: CGPoint) -> TreemapTile? {
        tiles.last { $0.rect.contains(p) }
    }

    /// Which node a right-click acts on, given the last hover hit.
    ///
    /// `layout` emits the zoom root itself as a depth-0 tile covering the whole
    /// canvas, so `deepestTile` returns *something* for every point inside the
    /// canvas — including the padding between tiles. A context menu must not
    /// offer "Open Terminal Here" for the zoom root just because the pointer sat
    /// on padding, so a depth-0 hit resolves to nil exactly as a miss does; this
    /// mirrors the `tile.depth > 0` guard the tap handler already applies.
    ///
    /// Pure, so the rule is unit-testable away from the view.
    public static func menuNode(
        hoverPath: String?,
        hoverDepth: Int,
        tree: TreemapNode?
    ) -> TreemapNode? {
        guard let hoverPath, hoverDepth > 0 else { return nil }
        return tree?.node(atPath: hoverPath)
    }

    // MARK: - Labels

    /// What fits in a tile, decided from sizes the caller measured — the
    /// decision is here so it can be tested; the text measurement stays with
    /// whoever owns the fonts.
    public static func labelFit(
        tileSize: CGSize,
        titleSize: CGSize,
        subtitleSize: CGSize
    ) -> LabelFit {
        guard tileSize.width >= 24, tileSize.height >= 12 else { return .none }
        guard titleSize.width <= tileSize.width, titleSize.height <= tileSize.height else { return .none }
        guard subtitleSize.width <= tileSize.width,
              titleSize.height + subtitleSize.height <= tileSize.height
        else { return .titleOnly }
        return .titleAndSubtitle
    }

    /// `"1.2k lines · 34 files"` for a folder, `"87 lines"` for a file.
    public static func subtitle(for node: TreemapNode) -> String {
        let lines = "\(formatLines(node.lines)) lines"
        guard node.isDir else { return lines }
        return lines + " · \(node.fileCount) files"
    }

    /// Three lines: name, root-relative path, then the totals. The file count
    /// is dropped for a file, where it is always 1.
    public static func tooltip(for node: TreemapNode) -> String {
        var totals = "\(formatLines(node.lines)) lines · \(formatBytes(node.bytes))"
        if node.isDir { totals += " · \(node.fileCount) files" }
        return "\(node.name)\n\(node.path)\n\(totals)"
    }

    // MARK: - Number formatting

    /// `999` → `"999"`, `1000` → `"1.0k"`, `1234` → `"1.2k"`.
    public static func formatLines(_ n: Int) -> String {
        n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
    }

    /// `512` → `"512 B"`, `2048` → `"2.0 KB"`, `1 << 20` → `"1.0 MB"`.
    public static func formatBytes(_ n: Int) -> String {
        if n >= 1 << 20 { return String(format: "%.1f MB", Double(n) / Double(1 << 20)) }
        if n >= 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
        return "\(n) B"
    }
}
