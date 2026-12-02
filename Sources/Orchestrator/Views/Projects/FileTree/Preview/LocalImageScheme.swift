import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// Serves the pictures a rendered Markdown page shows from disk: `orc-file:///abs/path.png`.
/// The page's `<base>` is its folder in this scheme, so `![x](shot.png)` and `![x](/abs/y.png)`
/// both load. Only image files are served; a picture wider or taller than 2400 px is
/// downsampled off the main thread (a 5K screenshot decoded whole costs ~60 MB per page).
final class LocalImageScheme: NSObject, WKURLSchemeHandler {
    static let scheme = "orc-file"
    private static let maxPixels = 2400

    /// `folder` as the page's base address in this scheme (ends in `/`).
    static func baseURL(forFolder folder: String) -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = ""
        components.path = folder.hasSuffix("/") ? folder : folder + "/"
        return components.string ?? "\(scheme)://\(folder)/"
    }

    /// The file a scheme address names.
    static func path(of url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        let path = url.path(percentEncoded: false)
        return path.isEmpty ? nil : path
    }

    private var stopped: Set<ObjectIdentifier> = []

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        guard let url = task.request.url, let path = Self.path(of: url),
              let type = UTType(filenameExtension: (path as NSString).pathExtension.lowercased()), type.conforms(to: .image) else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.load(path, type: type)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stopped.remove(id) == nil else { return }
                guard let (data, mime) = result else {
                    task.didFailWithError(URLError(.fileDoesNotExist))
                    return
                }
                task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    private static func load(_ path: String, type: UTType) -> (Data, String)? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let mime = type.preferredMIMEType ?? "application/octet-stream"
        guard !type.conforms(to: .svg), !type.conforms(to: .gif),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) > maxPixels else { return (data, mime) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return (data, mime) }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return (data, mime) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return (data, mime) }
        return (out as Data, "image/png")
    }
}
