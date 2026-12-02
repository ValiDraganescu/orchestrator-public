import SwiftUI

/// Variant C — two levels only (children + grandchildren of the zoom root), big rounded tiles,
/// every tile labelled with name + line count. Zoom is how you go deeper.
struct VariantC: View {
    let zoom: Node
    let topCount: Int
    let onHover: (Tile?, CGPoint) -> Void
    let onClick: (Tile) -> Void

    private let style = LayoutStyle(padding: 8, titleHeight: 24, maxDepth: 2)

    var body: some View {
        GeometryReader { geo in
            let tiles = layoutTree(root: zoom, in: CGRect(origin: .zero, size: geo.size), style: style)
            Canvas(rendersAsynchronously: false) { ctx, _ in
                for t in tiles where t.depth > 0 {
                    let r = t.rect.insetBy(dx: 2, dy: 2)
                    let path = Path(roundedRect: r, cornerRadius: 6)
                    ctx.fill(path, with: .color(Palette.fill(t.node, depth: t.depth, topCount: topCount)))
                    ctx.stroke(path, with: .color(.black.opacity(0.12)), lineWidth: 1)
                    let sub = t.node.isDir ? "\(formatLines(t.node.lines)) lines · \(t.node.fileCount) files" : "\(formatLines(t.node.lines)) lines"
                    if t.node.isDir && t.depth == 1 {
                        let band = CGRect(x: r.minX + 8, y: r.minY + 3, width: r.width - 16, height: style.titleHeight - 4)
                        draw(ctx, t.node.name, sub, in: band, size: 13)
                    } else {
                        draw(ctx, t.node.name, sub, in: r.insetBy(dx: 6, dy: 4), size: 12)
                    }
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): onHover(deepestTile(tiles, at: p), p)
                case .ended: onHover(nil, .zero)
                }
            }
            .onTapGesture { p in if let t = deepestTile(tiles, at: p) { onClick(t) } }
        }
    }

    private func draw(_ ctx: GraphicsContext, _ name: String, _ sub: String, in rect: CGRect, size: CGFloat) {
        guard rect.width >= 24, rect.height >= 12 else { return }
        let title = ctx.resolve(Text(name).font(.system(size: size, weight: .semibold)).foregroundStyle(Color.black.opacity(0.85)))
        let ts = title.measure(in: rect.size)
        guard ts.width <= rect.width else { return }
        let subtitle = ctx.resolve(Text(sub).font(.system(size: size - 2)).foregroundStyle(Color.black.opacity(0.55)))
        let ss = subtitle.measure(in: rect.size)
        let twoLines = ss.width <= rect.width && rect.height >= ts.height + ss.height
        let total = twoLines ? ts.height + ss.height : ts.height
        let y = rect.midY - total / 2
        ctx.draw(title, in: CGRect(x: rect.midX - ts.width / 2, y: y, width: ts.width, height: ts.height))
        if twoLines {
            ctx.draw(subtitle, in: CGRect(x: rect.midX - ss.width / 2, y: y + ts.height, width: ss.width, height: ss.height))
        }
    }
}
