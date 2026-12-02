import AVFoundation
import ImageIO
import PDFKit
import SwiftUI
import OrchestratorCore
import OrchestratorSyntax
import OrchestratorUI

/// The file viewer's body for images, SVGs, PDFs, video and audio. Reads
/// the file off the main actor and loads it again when `version` changes
/// (the file changed on disk). `info` gets the line the header shows:
/// "1920 × 1080 · 245 KB", "12 pages · 1.2 MB", "1920 × 1080 · 30 fps · H.264 · 0:42 · 3.1 MB".
struct MediaPreview: View {
    let path: String
    let kind: FileKind
    let version: Int
    /// SVG beside its source: render this text (the editor's, unsaved)
    /// instead of reading the file, so the preview follows typing.
    var liveText: String? = nil
    var find: FindSession? = nil
    @ObservedObject var zoom: PreviewZoom
    @Binding var info: String?

    private enum Loaded {
        case image(NSImage)
        case pdf(PDFDocument)
        case failed
    }

    @State private var loaded: Loaded?
    /// Audio and video: tags and stream details.
    @State private var details: MediaDetails?

    var body: some View {
        content
            .task(id: "\(path)#\(version)#\(liveText?.hashValue ?? 0)") {
                // Typing: coalesce a burst of keystrokes into one render.
                if liveText != nil, loaded != nil { try? await Task.sleep(nanoseconds: 150_000_000) }
                guard !Task.isCancelled else { return }
                await load()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .video:
            VideoPlayerPreview(url: URL(fileURLWithPath: path), version: version)
        case .audio:
            AudioPlayerPreview(url: URL(fileURLWithPath: path), version: version, details: details)
        default:
            switch loaded {
            case .image(let image):
                ImagePreview(image: image, zoom: zoom)
            case .pdf(let document):
                PDFPreview(document: document, zoom: zoom, path: path, find: find)
            case .failed:
                EmptyState(
                    icon: kind == .pdf ? "doc.richtext" : "photo",
                    iconSize: 40,
                    iconColor: Color.secondary.opacity(0.5),
                    title: kind == .pdf ? "Couldn't open PDF" : "Couldn't load image"
                )
            case nil:
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func load() async {
        let url = URL(fileURLWithPath: path)
        let kind = kind
        switch kind {
        case .video, .audio:
            let loaded = await Task.detached(priority: .userInitiated) { await MediaDetails.load(url: url) }.value
            guard !Task.isCancelled else { return }
            details = loaded
            info = loaded.summary.isEmpty ? nil : loaded.summary
        default:
            let live = liveText.map { Data($0.utf8) }
            let data = live != nil ? live : await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
            guard !Task.isCancelled else { return }
            guard let data else { return fail() }
            let size = Self.byteSize(data.count)
            if kind == .pdf {
                guard let document = PDFDocument(data: data) else { return fail() }
                loaded = .pdf(document)
                info = size
            } else {
                guard let image = NSImage(data: data) else { return fail() }
                loaded = .image(image)
                info = [Self.imageDetails(data: data, image: image, svg: kind == .svg), size]
                    .compactMap { $0 }.joined(separator: " · ")
            }
        }
    }

    private func fail() {
        loaded = .failed
        info = nil
    }

    // MARK: Info

    static func byteSize(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Pixel size from ImageIO (the point size of a @2x image is half), plus
    /// the frame count of an animation. An SVG has only its point size.
    private static func imageDetails(data: Data, image: NSImage, svg: Bool) -> String? {
        if svg {
            return "\(Int(image.size.width)) × \(Int(image.size.height))"
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let frames = CGImageSourceGetCount(source)
        return "\(width) × \(height)" + (frames > 1 ? " · \(frames) frames" : "")
    }
}
