import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// Takes a picture of a docs page for an agent (`docs_page_shot`): the page is loaded through
/// `DocsPageScheme` in a `WKWebView` that is in no window, so nothing appears on screen and no
/// window of the operator's is touched. A Markdown file is rendered by `DocsMarkdownPage`, as
/// the docs tool windows show it.
///
/// WebKit runs on the main actor; every wait is a callback or a timer, never a block.
/// One render at a time per project: a second call waits for the first.
@MainActor
public final class DocsPageShooter {
    public static let shared = DocsPageShooter()

    private var queues: [UUID: Task<Void, Never>] = [:]

    public init() {}

    /// What a docs web view runs at document start so `data-theme` on `<html>` is the theme.
    public static func themeScript(_ theme: String) -> String {
        "document.documentElement.setAttribute('data-theme', '\(theme)');"
    }

    public func shoot(_ plan: DocsPageShotPlan, timeout: TimeInterval = DocsPageShotPlan.timeout) async throws -> DocsPageShot {
        let previous = queues[plan.projectID]
        let render = Task { @MainActor () throws -> DocsPageShot in
            await previous?.value
            return try await self.render(plan, timeout: timeout)
        }
        queues[plan.projectID] = Task { @MainActor in _ = try? await render.value }
        return try await render.value
    }

    // MARK: - One render

    private func render(_ plan: DocsPageShotPlan, timeout: TimeInterval) async throws -> DocsPageShot {
        let deadline = Date().addingTimeInterval(timeout)
        var html: String?
        if plan.isMarkdown {
            let file = plan.file
            let theme = plan.theme
            html = await Task.detached(priority: .userInitiated) {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil as String? }
                return DocsMarkdownPage.html(markdown: text, theme: theme)
            }.value
            guard html != nil else { throw DocsPageShotError.missing(plan.path) }
        }

        let roots = DocsPageRoots()
        roots.set(DocsPageRoot(mainCheckout: plan.mainCheckout, docs: plan.docs), for: plan.projectID)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(DocsPageScheme(roots: roots), forURLScheme: DocsPageURL.scheme)
        if ArtifactURL.parse(plan.url) != nil { ArtifactBridge.install(on: configuration, roots: roots) }
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.themeScript(plan.theme), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: plan.width, height: plan.viewportHeight), configuration: configuration)
        // Pins `prefers-color-scheme` and the form controls to the theme.
        webView.appearance = NSAppearance(named: plan.theme == "dark" ? .darkAqua : .aqua)
        let navigation = Navigation(page: plan.url)
        webView.navigationDelegate = navigation
        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            ArtifactBridge.uninstall(from: configuration)
        }

        try await Self.within(deadline, "loading") { done in
            navigation.onDone = done
            if let html {
                webView.loadHTMLString(html, baseURL: plan.url)
            } else {
                webView.load(URLRequest(url: plan.url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        }

        var (settled, pageHeight) = try await Self.settle(webView, theme: plan.theme, deadline: deadline)
        var height = plan.viewportHeight
        if plan.fullPage {
            height = min(max(pageHeight, plan.viewportHeight), DocsPageShotPlan.maxHeight)
            if height != plan.viewportHeight {
                webView.setFrameSize(NSSize(width: plan.width, height: height))
                // Images the taller frame brought into view load now.
                let again = try await Self.settle(webView, theme: plan.theme, deadline: deadline)
                settled = settled && again.settled
                pageHeight = max(pageHeight, again.height)
            }
        }

        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = CGRect(x: 0, y: 0, width: plan.width, height: height)
        snapshot.snapshotWidth = NSNumber(value: plan.width)
        let image: NSImage = try await Self.within(deadline, "taking the picture") { done in
            webView.takeSnapshot(with: snapshot) { image, error in
                if let image {
                    done(.success(image))
                } else {
                    done(.failure(DocsPageShotError.failed("the page could not be drawn: \(error?.localizedDescription ?? "no picture")")))
                }
            }
        }
        guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw DocsPageShotError.failed("the page could not be drawn")
        }
        let picture = Pixels(image: pixels)
        let (width, output) = (plan.width, plan.output)
        try await Task.detached(priority: .userInitiated) {
            try Self.write(picture.image, width: width, height: height, to: output)
        }.value
        return DocsPageShot(file: output, width: width, height: height, theme: plan.theme,
                            cut: plan.fullPage && pageHeight > DocsPageShotPlan.maxHeight, pageHeight: pageHeight, settled: settled)
    }

    /// Waits for fonts and images (every image is asked for now, lazy or not), then reads the
    /// page's height. The wait ends by itself inside the page, so it can't outlive the deadline.
    private static func settle(_ webView: WKWebView, theme: String, deadline: Date) async throws -> (settled: Bool, height: Int) {
        let budget = max(0.2, deadline.timeIntervalSinceNow - 1)
        let script = """
        document.documentElement.setAttribute('data-theme', theme);
        document.querySelectorAll('img[loading="lazy"]').forEach(function (i) { i.loading = 'eager'; });
        const limit = new Promise(function (r) { setTimeout(function () { r(false); }, ms); });
        const ready = (async function () {
          if (document.fonts && document.fonts.ready) { await document.fonts.ready; }
          // An artifact's page: its first queries are answered and drawn.
          if (window.orc && window.orc._settled) { await window.orc._settled(); }
          const waiting = Array.from(document.images).filter(function (i) { return !i.complete; });
          await Promise.all(waiting.map(function (i) {
            return new Promise(function (r) {
              i.addEventListener('load', r, { once: true });
              i.addEventListener('error', r, { once: true });
            });
          }));
          await new Promise(function (r) { setTimeout(r, 80); });
          return true;
        })();
        const settled = await Promise.race([ready, limit]);
        const d = document.documentElement, b = document.body;
        return { settled: settled, height: Math.ceil(Math.max(d.scrollHeight, d.offsetHeight, b ? b.scrollHeight : 0)) };
        """
        let value: Any? = try await within(deadline, "waiting for fonts and images") { done in
            webView.callAsyncJavaScript(script, arguments: ["ms": Int(budget * 1000), "theme": theme], in: nil, in: .page) { result in
                switch result {
                case .success(let value): done(.success(value))
                case .failure(let error): done(.failure(DocsPageShotError.failed("the page's script failed: \(error.localizedDescription)")))
                }
            }
        }
        let answer = value as? [String: Any] ?? [:]
        let height = (answer["height"] as? NSNumber)?.intValue ?? 0
        return ((answer["settled"] as? Bool) ?? false, height)
    }

    /// Starts something that answers through a callback and waits for it, or for the deadline.
    private static func within<T>(_ deadline: Date, _ what: String,
                                  _ start: (@escaping @MainActor (Result<T, Error>) -> Void) -> Void) async throws -> T {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw DocsPageShotError.timedOut(what) }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            var pending: CheckedContinuation<T, Error>? = continuation
            let finish: @MainActor (Result<T, Error>) -> Void = { result in
                guard let waiting = pending else { return }
                pending = nil
                waiting.resume(with: result)
            }
            Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { _ in
                MainActor.assumeIsolated { finish(.failure(DocsPageShotError.timedOut(what))) }
            }
            start(finish)
        }
    }

    /// A PNG of exactly `width` × `height` pixels, whatever scale the snapshot came in.
    nonisolated private static func write(_ image: CGImage, width: Int, height: Int, to output: URL) throws {
        var final = image
        if image.width != width || image.height != height {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw DocsPageShotError.failed("the picture could not be made (\(width)×\(height))")
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { throw DocsPageShotError.failed("the picture could not be made") }
            final = scaled
        }
        do {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw DocsPageShotError.failed("the folder for \(output.path) could not be made: \(error.localizedDescription)")
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw DocsPageShotError.failed("\(output.path) could not be written")
        }
        CGImageDestinationAddImage(destination, final, nil)
        guard CGImageDestinationFinalize(destination) else { throw DocsPageShotError.failed("\(output.path) could not be written") }
    }

    private struct Pixels: @unchecked Sendable {
        let image: CGImage
    }

    /// Tells when the page is in, and keeps it from going anywhere else.
    private final class Navigation: NSObject, WKNavigationDelegate {
        let page: URL
        var onDone: (@MainActor (Result<Void, Error>) -> Void)?

        init(page: URL) {
            self.page = page
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onDone?(.success(()))
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onDone?(.failure(DocsPageShotError.failed("the page did not load: \(error.localizedDescription)")))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onDone?(.failure(DocsPageShotError.failed("the page did not load: \(error.localizedDescription)")))
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onDone?(.failure(DocsPageShotError.failed("the page's process ended")))
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            let scheme = url.scheme?.lowercased() ?? ""
            if let frame = navigationAction.targetFrame, !frame.isMainFrame {
                return decisionHandler(scheme == DocsPageURL.scheme || scheme == ArtifactURL.scheme || scheme == "about" ? .allow : .cancel)
            }
            // Only the page itself: a script can't send the picture somewhere else.
            let samePage = DocsPageURL.sameDocument(page, url) || (ArtifactURL.sameArtifact(page, url) && page.path == url.path)
            decisionHandler(scheme == "about" || samePage ? .allow : .cancel)
        }
    }
}
