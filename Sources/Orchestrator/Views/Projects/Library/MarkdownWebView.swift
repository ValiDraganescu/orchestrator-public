import SwiftUI
import WebKit

/// `WKWebView` wrapper that renders HTML produced by
/// `MarkdownRenderer.render(...)`. Matches the markdown rendering pattern in
/// `Sources/Orchestrator/PRDView.swift` — duplicated because the markdown renderer
/// type lives in the executable target. Same "transparent background, no
/// drawsBackground" trick so the rendered page blends with the dark
/// content pane.
struct MarkdownWebView: NSViewRepresentable {
    let html: String

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        nsView.loadHTMLString(html, baseURL: nil)
    }
}
