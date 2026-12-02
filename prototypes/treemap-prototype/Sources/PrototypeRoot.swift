import AppKit
import SwiftUI

/// PROTOTYPE — throwaway. Winning variant C only (A and B live on branch prototype/treemap-variants). Esc zooms out.
struct PrototypeRoot: View {
    let tree: Node
    @State private var zoom: Node
    @State private var hover: Tile?
    @State private var hoverPoint: CGPoint = .zero
    @State private var status = "Click a folder to zoom, a file to \"open\" it."

    init(tree: Node) { self.tree = tree; _zoom = State(initialValue: tree) }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumb
            ZStack(alignment: .topLeading) {
                VariantC(zoom: zoom, topCount: tree.children.count, onHover: hovered, onClick: clicked)
                if let h = hover { tooltip(h) }
            }
            statusBar
        }
        .onAppear { installKeys() }
    }

    private var breadcrumb: some View {
        HStack(spacing: 4) {
            ForEach(Array(zoom.ancestors.enumerated()), id: \.element.id) { i, n in
                if i > 0 { Text("›").foregroundStyle(.secondary) }
                Button(n.name) { zoom = n }.buttonStyle(.plain).fontWeight(n === zoom ? .semibold : .regular)
            }
            Spacer()
            Text("\(formatLines(zoom.lines)) lines · \(zoom.fileCount) files").foregroundStyle(.secondary)
        }
        .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 6)
        .background(.bar)
    }

    private var statusBar: some View {
        Text(status).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 4).background(.bar)
    }

    private func tooltip(_ t: Tile) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t.node.name).fontWeight(.semibold)
            Text(t.node.path.isEmpty ? "/" : t.node.path).foregroundStyle(.secondary)
            Text("\(formatLines(t.node.lines)) lines · \(formatBytes(t.node.bytes))" + (t.node.isDir ? " · \(t.node.fileCount) files" : ""))
        }
        .font(.system(size: 11)).padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .shadow(radius: 4)
        .offset(x: hoverPoint.x + 14, y: hoverPoint.y + 14)
        .allowsHitTesting(false)
    }

    private func hovered(_ t: Tile?, _ p: CGPoint) { hover = t; hoverPoint = p }

    private func clicked(_ t: Tile) {
        if t.node.isDir {
            if t.node !== zoom { zoom = t.node; hover = nil; status = "zoom → \(t.node.path.isEmpty ? "/" : t.node.path)" }
        } else {
            status = "open \(t.node.path)   (would call IDEA /api/file)"
        }
    }

    private func installKeys() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            switch e.keyCode {
            case 53:
                if let p = zoom.parent { zoom = p; hover = nil; status = "zoom out → \(p.path.isEmpty ? "/" : p.path)" }
                return nil
            default: return e
            }
        }
    }
}
