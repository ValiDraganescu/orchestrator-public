import AppKit
import SwiftUI

/// An image (or rendered SVG) in an AppKit scroll view: pinch or the
/// header's buttons zoom, it starts fitted to the pane (never enlarged
/// past 100%), stays centred while smaller than the pane, and refits on
/// resize until the user zooms. Transparent areas show the viewer's own
/// ground (light or dark with the theme), not a checkerboard: zoomed out,
/// its checks turned into a moiré that tired the eyes. From 300% pixels
/// stay sharp, to inspect them. GIFs animate.
struct ImagePreview: NSViewRepresentable {
    let image: NSImage
    let zoom: PreviewZoom

    func makeNSView(context: Context) -> ImagePreviewScrollView {
        let view = ImagePreviewScrollView()
        view.zoom = zoom
        view.show(image)
        zoom.target = view
        return view
    }

    func updateNSView(_ view: ImagePreviewScrollView, context: Context) {
        view.zoom = zoom
        zoom.target = view
        if view.image !== image { view.show(image) }
    }
}

final class ImagePreviewScrollView: NSScrollView, PreviewZoomTarget {
    weak var zoom: PreviewZoom?
    private(set) var image: NSImage?
    /// Draws nothing: the content sheet behind shows through.
    private let canvas = NSView()
    private let imageView = NSImageView()
    private var fitting = true

    init() {
        super.init(frame: .zero)
        contentView = CenteringClipView()
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        allowsMagnification = true
        minMagnification = 0.02
        maxMagnification = 64
        imageView.imageScaling = .scaleAxesIndependently
        imageView.animates = true
        imageView.wantsLayer = true
        canvas.addSubview(imageView)
        documentView = canvas
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ image: NSImage) {
        let replacing = self.image != nil
        self.image = image
        imageView.image = image
        let size = NSSize(width: max(image.size.width, 1), height: max(image.size.height, 1))
        canvas.frame = NSRect(origin: .zero, size: size)
        imageView.frame = canvas.bounds
        // The same file re-rendered (an agent rewrote it) keeps the zoom.
        if !replacing || fitting { fit() } else { report() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if fitting { fit() }
    }

    // MARK: PreviewZoomTarget

    func zoom(by factor: CGFloat) {
        fitting = false
        let center = NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        setMagnification(min(max(magnification * factor, minMagnification), maxMagnification), centeredAt: center)
        report()
    }

    func zoomToFit() {
        fitting = true
        fit()
    }

    func zoomToActualSize() {
        fitting = false
        magnification = 1
        report()
    }

    private func fit() {
        let available = contentSize
        let size = canvas.frame.size
        guard available.width > 0, available.height > 0, size.width > 0, size.height > 0 else { return }
        let scale = min(available.width / size.width, available.height / size.height, 1)
        magnification = max(scale, minMagnification)
        report()
    }

    @objc private func userMagnified() {
        fitting = false
        report()
    }

    private func report() {
        imageView.layer?.magnificationFilter = magnification >= 3 ? .nearest : .linear
        zoom?.report(magnification: magnification, fitting: fitting)
    }
}

/// Keeps a document smaller than the pane in its middle.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width {
            rect.origin.x = (document.frame.width - rect.width) / 2
        }
        if rect.height > document.frame.height {
            rect.origin.y = (document.frame.height - rect.height) / 2
        }
        return rect
    }
}
