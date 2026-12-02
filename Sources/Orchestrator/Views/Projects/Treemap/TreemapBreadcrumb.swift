import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// The crumb row above the canvas: project name › folder › folder.
///
/// The first crumb is always the project and zooms to the root; each further
/// crumb is one component of the zoom path and zooms to that prefix. The last
/// crumb is where we already are, so it is plain text rather than a button —
/// nothing to click, nothing to mis-click.
struct TreemapBreadcrumb: View {

    @ObservedObject var model: ProjectTreemapModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                if index > 0 {
                    Text("\u{203A}")
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                if index == crumbs.count - 1 {
                    Text(crumb.title)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                } else {
                    Button(crumb.title) {
                        model.zoom(to: crumb.path)
                    }
                    .buttonStyle(.plain)
                    .lineLimit(1)
                }
            }
        }
        .scaledFont(.system(size: 13))
    }

    /// Root crumb first (the project, path ""), then one per zoom-path
    /// component with its cumulative prefix as the zoom target.
    private var crumbs: [(title: String, path: String)] {
        var all: [(title: String, path: String)] = [(model.projectName, "")]
        for prefix in TreemapZoomPath.crumbs(model.zoomPath) {
            let name = prefix.split(separator: "/").last.map(String.init) ?? prefix
            all.append((name, prefix))
        }
        return all
    }
}
