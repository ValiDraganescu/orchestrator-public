import SwiftUI
import OrchestratorUI

/// What the header's zoom buttons drive: the image or PDF view showing.
@MainActor
protocol PreviewZoomTarget: AnyObject {
    func zoom(by factor: CGFloat)
    func zoomToFit()
    func zoomToActualSize()
}

/// The zoom state the header shows, and its buttons. The preview view
/// registers as `target` and reports changes with `report`. Reports are
/// deferred a tick: they come from AppKit callbacks that can run inside a
/// SwiftUI update (render-cycle safety).
@MainActor
final class PreviewZoom: ObservableObject {
    @Published private(set) var percent = 100
    @Published private(set) var fitting = true
    /// PDF only: "3 / 12".
    @Published private(set) var pageLabel: String?
    weak var target: PreviewZoomTarget?

    /// Another file opened: nothing reported yet. (The new preview view
    /// sets `target` itself.)
    func reset() {
        percent = 100
        fitting = true
        pageLabel = nil
    }

    func zoomIn() { target?.zoom(by: 1.25) }
    func zoomOut() { target?.zoom(by: 0.8) }
    func fit() { target?.zoomToFit() }
    func actualSize() { target?.zoomToActualSize() }

    func report(magnification: CGFloat, fitting: Bool) {
        let percent = Int((magnification * 100).rounded())
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.percent != percent { self.percent = percent }
            if self.fitting != fitting { self.fitting = fitting }
        }
    }

    func report(page: Int, of count: Int) {
        let label = count > 0 ? "\(page) / \(count)" : nil
        DispatchQueue.main.async { [weak self] in
            if self?.pageLabel != label { self?.pageLabel = label }
        }
    }
}

/// [−] 100% [+] [Fit] in the viewer header.
struct PreviewZoomControls: View {
    @ObservedObject var zoom: PreviewZoom

    var body: some View {
        HStack(spacing: 2) {
            if let page = zoom.pageLabel {
                Text(page)
                    .scaledFont(.system(size: 11).monospacedDigit())
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .padding(.trailing, 6)
            }
            iconButton("minus", help: "Zoom Out", action: zoom.zoomOut)
            Button(action: zoom.actualSize) {
                Text("\(zoom.percent)%")
                    .scaledFont(.system(size: 11).monospacedDigit())
                    .frame(minWidth: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Actual Size")
            iconButton("plus", help: "Zoom In", action: zoom.zoomIn)
            Button(action: zoom.fit) {
                Text("Fit")
                    .scaledFont(.system(size: 11, weight: zoom.fitting ? .semibold : .regular))
                    .foregroundStyle(zoom.fitting ? Color.accentColor : .secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Zoom to Fit")
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
