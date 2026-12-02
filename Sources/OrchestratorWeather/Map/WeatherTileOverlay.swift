import CoreImage
import ImageIO
import MapKit
import UniformTypeIdentifiers

/// One timeline frame as a MapKit tile overlay. Past the service's deepest
/// zoom it enlarges the parent tile instead of showing nothing, and it
/// says when the tiles it was asked for have all arrived, so the map can
/// swap frames without a blank flash.
public final class WeatherTileOverlay: MKTileOverlay {
    public let frame: WeatherMapFrame
    /// Called on the main queue once every requested tile has loaded.
    public var onSettled: (() -> Void)?
    /// The frame has finished loading and is what the map shows.
    public var isSettledOnScreen = false

    private var pending = 0
    private let lock = NSLock()

    public init(frame: WeatherMapFrame) {
        self.frame = frame
        super.init(urlTemplate: nil)
        canReplaceMapContent = false
        tileSize = CGSize(width: frame.tileSize, height: frame.tileSize)
        minimumZ = 0
        maximumZ = 20
    }

    public override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        begin()
        let depth = max(path.z - frame.maxZoom, 0)
        let source = MKTileOverlayPath(x: path.x >> depth, y: path.y >> depth, z: path.z - depth,
                                       contentScaleFactor: path.contentScaleFactor)
        guard let url = frame.tileURL(z: source.z, x: source.x, y: source.y) else {
            result(nil, nil); end(); return
        }
        WeatherTileCache.shared.data(for: url, forecast: !frame.isRadar, clearingPale: frame.clearsPaleColors) { [weak self] data in
            defer { self?.end() }
            guard let data else { result(nil, nil); return }
            guard depth > 0 else { result(data, nil); return }
            let parts = 1 << depth
            result(Self.crop(data, column: path.x - source.x * parts, row: path.y - source.y * parts,
                             parts: parts, size: self?.frame.tileSize ?? 256), nil)
        }
    }

    /// The sub-square of a parent tile that covers a deeper tile, scaled up.
    private static func crop(_ data: Data, column: Int, row: Int, parts: Int, size: Int) -> Data? {
        guard let image = TileImage.decode(data) else { return nil }
        let side = CGFloat(image.width) / CGFloat(parts)
        let rect = CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side).integral
        guard let piece = image.cropping(to: rect),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(piece, in: CGRect(x: 0, y: 0, width: size, height: size))
        return context.makeImage().flatMap(TileImage.png)
    }

    private func begin() {
        lock.lock(); pending += 1; lock.unlock()
    }

    private func end() {
        lock.lock(); pending -= 1; let done = pending == 0; lock.unlock()
        guard done else { return }
        DispatchQueue.main.async { [weak self] in self?.onSettled?() }
    }
}

/// Tiles in memory and on disk, so a loop through the timeline only
/// downloads each tile once (RainViewer allows 100 requests a minute).
public final class WeatherTileCache: @unchecked Sendable {
    public static let shared = WeatherTileCache()

    private let memory = NSCache<NSURL, NSData>()
    private let session: URLSession

    private init() {
        memory.totalCostLimit = 48 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 120 * 1024 * 1024,
                                          directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
                                              .first?.appendingPathComponent("weather-tiles"))
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: configuration)
    }

    /// `forecast`: WeatherAPI's tiles draw the model grid as hard squares;
    /// they're blurred into a smooth field (and pale colours cleared).
    public func data(for url: URL, forecast: Bool = false, clearingPale: Bool = false,
              completion: @escaping (Data?) -> Void) {
        let key = (forecast ? URL(string: url.absoluteString + "#smooth") ?? url : url) as NSURL
        if let cached = memory.object(forKey: key) {
            completion(cached as Data); return
        }
        session.dataTask(with: url) { [memory] data, response, _ in
            guard var data, (response as? HTTPURLResponse)?.statusCode == 200 else {
                completion(nil); return
            }
            if forecast, let smooth = Self.smooth(data) { data = smooth }
            if clearingPale, let cleared = Self.clearPale(data) { data = cleared }
            memory.setObject(data as NSData, forKey: key, cost: data.count)
            completion(data)
        }.resume()
    }

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private static func smooth(_ data: Data) -> Data? {
        guard let input = CIImage(data: data) else { return nil }
        let extent = input.extent
        // Clamp first so the tile's edges don't blur into transparency
        // (that would draw seams between tiles).
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 5).cropped(to: extent)
        guard let output = ciContext.createCGImage(blurred, from: extent) else { return nil }
        return TileImage.png(output)
    }

    /// Fades each pixel by how close it is to white: white goes fully
    /// clear, light tints stay faint, saturated colours keep their alpha.
    private static func clearPale(_ data: Data) -> Data? {
        guard let image = TileImage.decode(data) else { return nil }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3])
            guard a > 0 else { continue }
            // Un-premultiply to read the colour, then scale everything.
            let r = Double(pixels[i]) / a, g = Double(pixels[i + 1]) / a, b = Double(pixels[i + 2]) / a
            let keep = min(max((1 - min(r, g, b)) * 3, 0), 1)
            pixels[i] = UInt8(Double(pixels[i]) * keep)
            pixels[i + 1] = UInt8(Double(pixels[i + 1]) * keep)
            pixels[i + 2] = UInt8(Double(pixels[i + 2]) * keep)
            pixels[i + 3] = UInt8(a * keep)
        }
        guard let cleared = context.makeImage() else { return nil }
        return TileImage.png(cleared)
    }
}

/// PNG in and out without UIKit or AppKit.
private enum TileImage {
    public static func decode(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    public static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
