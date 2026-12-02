import Quartz
import SwiftUI

/// Everything the viewer has no view of its own for (Office and iWork
/// documents, archives, fonts, 3D models, text over 2 MB, …): the system
/// Quick Look preview, the same as space in Finder.
struct QuickLookPreview: NSViewRepresentable {
    let url: URL
    let version: Int

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = false
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        context.coordinator.loaded = (url, version)
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        guard context.coordinator.loaded.url != url || context.coordinator.loaded.version != version else { return }
        context.coordinator.loaded = (url, version)
        view.previewItem = url as NSURL
        view.refreshPreviewItem()
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) {
        view.close()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var loaded: (url: URL?, version: Int) = (nil, 0)
    }
}
