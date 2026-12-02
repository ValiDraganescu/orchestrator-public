import PDFKit
import SwiftUI
import OrchestratorSyntax

/// A PDF in PDFKit's view: continuous pages, fitted to the pane width
/// until the user zooms, pinch to zoom, text selectable. The header shows
/// the page in view and the zoom. ⌘F finds in its text (`PDFFinder`).
struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument
    let zoom: PreviewZoom
    /// The file, for reading its text off the main actor.
    var path: String?
    var find: FindSession?

    func makeNSView(context: Context) -> PDFPreviewView {
        let view = PDFPreviewView()
        view.zoom = zoom
        view.show(document)
        zoom.target = view
        attach(view)
        return view
    }

    func updateNSView(_ view: PDFPreviewView, context: Context) {
        view.zoom = zoom
        zoom.target = view
        attach(view)
        if view.document !== document {
            view.show(document)
            view.finder.documentDidChange()
        }
    }

    private func attach(_ view: PDFPreviewView) {
        view.finder.path = path
        guard let find else { return }
        view.findSession = find
        view.finder.session = find
        find.register(view.finder, for: .rendered)
    }
}

final class PDFPreviewView: PDFView, PreviewZoomTarget, FindPaneView {
    weak var zoom: PreviewZoom?
    weak var findSession: FindSession?
    var findPane: FindSession.Pane { .rendered }
    private(set) lazy var finder = PDFFinder(view: self)

    override func performTextFinderAction(_ sender: Any?) {
        guard let findSession else { return super.performTextFinderAction(sender) }
        FindMenuAction.perform(sender, session: findSession, pane: findPane)
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        findSession.map { FindMenuAction.perform(sender, session: $0, pane: findPane) }
    }

    init() {
        super.init(frame: .zero)
        displayMode = .singlePageContinuous
        displaysPageBreaks = true
        autoScales = true
        backgroundColor = .underPageBackgroundColor
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .PDFViewScaleChanged, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .PDFViewPageChanged, object: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The same file re-rendered keeps its page.
    func show(_ document: PDFDocument) {
        let page = currentPage.flatMap { self.document?.index(for: $0) }
        self.document = document
        if let page, let target = document.page(at: min(page, document.pageCount - 1)) {
            go(to: target)
        }
        changed()
    }

    func zoom(by factor: CGFloat) {
        autoScales = false
        scaleFactor = min(max(scaleFactor * factor, 0.1), 16)
    }

    func zoomToFit() {
        autoScales = true
        changed()
    }

    func zoomToActualSize() {
        autoScales = false
        scaleFactor = 1
    }

    @objc private func changed() {
        zoom?.report(magnification: scaleFactor, fitting: autoScales)
        let count = document?.pageCount ?? 0
        let page = currentPage.flatMap { document?.index(for: $0) }.map { $0 + 1 } ?? 1
        zoom?.report(page: page, of: count)
    }
}
