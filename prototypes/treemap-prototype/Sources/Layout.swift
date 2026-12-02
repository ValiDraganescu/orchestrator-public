import CoreGraphics
import Foundation

/// PROTOTYPE — throwaway. Squarified treemap layout (Bruls, Huizing, van Wijk).
struct Tile {
    let node: Node
    let rect: CGRect
    let depth: Int   // 0 = the zoom root
}

struct LayoutStyle {
    var padding: CGFloat
    var titleHeight: CGFloat
    var maxDepth: Int?      // nil = to the leaves
}

func layoutTree(root: Node, in rect: CGRect, style: LayoutStyle) -> [Tile] {
    var tiles: [Tile] = []
    place(root, rect, 0, style, &tiles)
    return tiles
}

private func place(_ node: Node, _ rect: CGRect, _ depth: Int, _ style: LayoutStyle, _ tiles: inout [Tile]) {
    tiles.append(Tile(node: node, rect: rect, depth: depth))
    guard node.isDir else { return }
    if let md = style.maxDepth, depth >= md { return }
    var inner = rect.insetBy(dx: style.padding, dy: style.padding)
    if depth > 0, inner.height > style.titleHeight * 2 {
        inner.origin.y += style.titleHeight
        inner.size.height -= style.titleHeight
    }
    guard inner.width > 2, inner.height > 2 else { return }
    let kids = node.children.filter { $0.lines > 0 }
    for (child, r) in squarify(kids, in: inner) {
        place(child, r, depth + 1, style, &tiles)
    }
}

func squarify(_ items: [Node], in rect: CGRect) -> [(Node, CGRect)] {
    let total = items.reduce(0.0) { $0 + Double($1.lines) }
    guard total > 0, rect.width > 0, rect.height > 0 else { return [] }
    let scale = Double(rect.width * rect.height) / total
    let areas = items.map { Double($0.lines) * scale }
    var result: [(Node, CGRect)] = []
    var remaining = rect
    var row: [Int] = []

    func worst(_ row: [Int], _ w: Double) -> Double {
        let s = row.reduce(0.0) { $0 + areas[$1] }
        guard s > 0, w > 0 else { return .infinity }
        let mx = row.map { areas[$0] }.max()!, mn = row.map { areas[$0] }.min()!
        return max(w * w * mx / (s * s), s * s / (w * w * mn))
    }

    func layoutRow(_ row: [Int]) {
        let s = row.reduce(0.0) { $0 + areas[$1] }
        if remaining.width >= remaining.height {
            let colW = CGFloat(s / Double(remaining.height))
            var y = remaining.minY
            for idx in row {
                let h = CGFloat(areas[idx] / Double(colW))
                result.append((items[idx], CGRect(x: remaining.minX, y: y, width: colW, height: h)))
                y += h
            }
            remaining.origin.x += colW; remaining.size.width -= colW
        } else {
            let rowH = CGFloat(s / Double(remaining.width))
            var x = remaining.minX
            for idx in row {
                let w = CGFloat(areas[idx] / Double(rowH))
                result.append((items[idx], CGRect(x: x, y: remaining.minY, width: w, height: rowH)))
                x += w
            }
            remaining.origin.y += rowH; remaining.size.height -= rowH
        }
    }

    var i = 0
    while i < items.count {
        guard remaining.width > 0.5, remaining.height > 0.5 else { break }
        let w = Double(min(remaining.width, remaining.height))
        if row.isEmpty || worst(row + [i], w) <= worst(row, w) {
            row.append(i); i += 1
        } else {
            layoutRow(row); row = []
        }
    }
    if !row.isEmpty { layoutRow(row) }
    return result
}

/// Deepest tile under a point (tiles are in preorder, so the last hit is the deepest).
func deepestTile(_ tiles: [Tile], at p: CGPoint) -> Tile? {
    tiles.last { $0.rect.contains(p) }
}

func formatLines(_ n: Int) -> String {
    n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
}

func formatBytes(_ n: Int) -> String {
    n >= 1 << 20 ? String(format: "%.1f MB", Double(n) / Double(1 << 20))
        : n >= 1024 ? String(format: "%.1f KB", Double(n) / 1024) : "\(n) B"
}
