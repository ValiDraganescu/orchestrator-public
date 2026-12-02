import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// The treemap itself: a `Canvas` that draws the squarified layout of the
/// model's zoom root, hit-tests the pointer for hover and clicks, and floats
/// a tooltip next to the cursor.
///
/// Render-cycle safety (CLAUDE.md): the layout is computed in `body`, which
/// is fine — `TreemapLayout.layout` is a pure function of the tree and the
/// canvas size, it touches no `@Published` state and spawns no process.
/// Every *write* (`zoom(to:)`, `zoomOut()`, `hover`) happens inside a hover,
/// tap or key-press closure.
struct TreemapCanvas: View {

    @ObservedObject var model: ProjectTreemapModel

    /// The project being drawn — passed straight to the context menu, whose
    /// "Open Terminal Here" / "New Claude Here" parent it is.
    @ObservedObject var root: RootProject

    /// What a click on a file tile does. T12 wires this to IDEA; the pane
    /// passes a logging closure for now.
    var onFileClick: (TreemapNode) -> Void

    /// Shows the pane's toast, for the menu's Copy Relative Path.
    var showToast: (String) -> Void

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let tiles = tiles(in: size)
            ZStack(alignment: .topLeading) {
                Canvas(rendersAsynchronously: false) { ctx, _ in
                    draw(tiles: tiles, in: ctx)
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        let hit = TreemapLayout.deepestTile(tiles, at: point)
                        model.hover = hit.map {
                            TreemapHover(nodePath: $0.node.path, point: point, depth: $0.depth)
                        }
                    case .ended:
                        model.hover = nil
                    }
                }
                .onTapGesture { point in
                    handleTap(at: point, tiles: tiles)
                }
                // A `.contextMenu` on a `Canvas` is told nothing about where
                // the pointer was, so the menu resolves its target from the
                // last hover hit — `onContinuousHover` above has already
                // recorded the deepest tile under the pointer, and a
                // right-click moves the pointer there first. Reading
                // `model.hover` here is a read, not a write, so it is safe
                // from this builder.
                //
                // The hover is *not* nil over padding: `TreemapLayout.layout`
                // emits the zoom root as a depth-0 tile covering the canvas,
                // so `deepestTile` always hits something inside it. The
                // depth-0 case is what means "no tile here", and
                // `TreemapLayout.menuNode` is the pure rule that maps it to
                // nil so `TreemapContextMenu` renders nothing — the same
                // `depth > 0` guard `handleTap` applies.
                //
                // The menu attaches to the canvas — a stable view, not a
                // `List` row — so the sheet-hoisting hazard in CLAUDE.md
                // does not apply.
                .contextMenu {
                    TreemapContextMenu(
                        node: TreemapLayout.menuNode(
                            hoverPath: model.hover?.nodePath,
                            hoverDepth: model.hover?.depth ?? 0,
                            tree: model.tree),
                        root: root,
                        model: model,
                        showToast: showToast
                    )
                }
                if let hover = model.hover,
                   let node = model.tree?.node(atPath: hover.nodePath) {
                    tooltip(for: node, at: hover.point, canvas: size)
                }
            }
        }
    }

    // MARK: - Layout

    /// The tiles for the current zoom root. Pure: no state is written here.
    private func tiles(in size: CGSize) -> [TreemapTile] {
        guard let root = model.zoomRoot else { return [] }
        return TreemapLayout.layout(root: root, in: CGRect(origin: .zero, size: size))
    }

    /// Number of top-level folders — the hue denominator, so a project's
    /// colours don't shift when you zoom into one of its folders.
    private var topCount: Int {
        model.tree?.children.filter { $0.isDir }.count ?? 1
    }

    // MARK: - Drawing

    private func draw(tiles: [TreemapTile], in ctx: GraphicsContext) {
        let style = TreemapLayoutStyle.standard
        let count = topCount
        // Depth 0 is the zoom root: it is the canvas itself, not a tile, so
        // drawing it would just paint over everything.
        for tile in tiles where tile.depth > 0 {
            let rect = tile.rect.insetBy(dx: style.tileInset, dy: style.tileInset)
            guard rect.width > 0, rect.height > 0 else { continue }
            let path = Path(roundedRect: rect, cornerRadius: style.cornerRadius)
            ctx.fill(path, with: .color(color(TreemapColors.fill(
                for: tile.node, depth: tile.depth, topCount: count))))
            ctx.stroke(
                path,
                with: .color(.black.opacity(TreemapColors.strokeAlpha)),
                lineWidth: 1)

            // A depth-1 folder reserved a title band in the layout, so its
            // label goes there; everything else is centred in its tile.
            if tile.node.isDir, tile.depth == 1 {
                let band = CGRect(
                    x: rect.minX + 8,
                    y: rect.minY + 3,
                    width: rect.width - 16,
                    height: style.titleHeight - 4)
                drawLabel(tile, in: band, centred: false, ctx: ctx)
            } else {
                drawLabel(tile, in: rect.insetBy(dx: 6, dy: 4), centred: true, ctx: ctx)
            }
        }
    }

    /// Draw the name and — if it fits beside it — the subtitle. What fits is
    /// `TreemapLayout.labelFit`'s call, from sizes measured here: the rule is
    /// testable, the fonts stay with the view that owns them.
    private func drawLabel(
        _ tile: TreemapTile,
        in rect: CGRect,
        centred: Bool,
        ctx: GraphicsContext
    ) {
        guard rect.width > 0, rect.height > 0 else { return }
        let titleSize = TreemapColors.titleFontSize(depth: tile.depth)
        let title = ctx.resolve(Text(tile.node.name)
            .font(.system(size: titleSize, weight: .semibold))
            .foregroundStyle(Color.black.opacity(TreemapColors.titleAlpha)))
        let subtitle = ctx.resolve(Text(TreemapLayout.subtitle(for: tile.node))
            .font(.system(size: TreemapColors.subtitleFontSize(depth: tile.depth)))
            .foregroundStyle(Color.black.opacity(TreemapColors.subtitleAlpha)))
        let ts = title.measure(in: rect.size)
        let ss = subtitle.measure(in: rect.size)

        switch TreemapLayout.labelFit(tileSize: rect.size, titleSize: ts, subtitleSize: ss) {
        case .none:
            return
        case .titleOnly:
            let y = centred ? rect.midY - ts.height / 2 : rect.minY
            let x = centred ? rect.midX - ts.width / 2 : rect.minX
            ctx.draw(title, in: CGRect(x: x, y: y, width: ts.width, height: ts.height))
        case .titleAndSubtitle:
            let total = ts.height + ss.height
            let y = centred ? rect.midY - total / 2 : rect.minY
            let titleX = centred ? rect.midX - ts.width / 2 : rect.minX
            let subX = centred ? rect.midX - ss.width / 2 : rect.minX
            ctx.draw(title, in: CGRect(x: titleX, y: y, width: ts.width, height: ts.height))
            ctx.draw(subtitle, in: CGRect(
                x: subX, y: y + ts.height, width: ss.width, height: ss.height))
        }
    }

    private func color(_ hsb: TreemapHSB) -> Color {
        Color(hue: hsb.hue, saturation: hsb.saturation, brightness: hsb.brightness)
    }

    // MARK: - Interaction

    private func handleTap(at point: CGPoint, tiles: [TreemapTile]) {
        guard let tile = TreemapLayout.deepestTile(tiles, at: point) else { return }
        // Depth 0 is the zoom root; clicking the background must not
        // "zoom into" where we already are.
        guard tile.depth > 0 else { return }
        if tile.node.isDir {
            model.zoom(to: tile.node.path)
        } else {
            onFileClick(tile.node)
        }
    }

    // MARK: - Tooltip

    /// Floating detail for the hovered node, offset from the pointer and
    /// clamped so it never leaves the canvas. Non-interactive: it must never
    /// steal the hover it is describing.
    private func tooltip(for node: TreemapNode, at point: CGPoint, canvas: CGSize) -> some View {
        let width: CGFloat = 240
        let height: CGFloat = 58
        let x = min(max(0, point.x + 12), max(0, canvas.width - width))
        let y = min(max(0, point.y + 12), max(0, canvas.height - height))
        return VStack(alignment: .leading, spacing: 2) {
            Text(node.name)
                .scaledFont(.system(size: 11, weight: .semibold))
            Text(node.path.isEmpty ? "/" : node.path)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text(totals(for: node))
                .scaledFont(.system(size: 11))
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(8)
        .frame(maxWidth: width, alignment: .leading)
        // A floating tooltip over the map: the system's glass.
        .glassPanel(cornerRadius: 10)
        .offset(x: x, y: y)
        .allowsHitTesting(false)
    }

    /// The third tooltip line — the totals half of `TreemapLayout.tooltip`,
    /// which formats all three lines; name and path are drawn as their own
    /// `Text`s above so they can be styled apart.
    private func totals(for node: TreemapNode) -> String {
        TreemapLayout.tooltip(for: node)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .last
            .map(String.init) ?? ""
    }
}
