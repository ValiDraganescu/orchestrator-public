import CoreGraphics
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// A scene painting, decoded, and whether it carries the weather's sky.
public struct ScenePainting {
    public let image: CGImage
    /// The weather's sky and air are painted in (`SceneContext.PaintedSky.carriesSky`).
    public let carriesSky: Bool
}

extension SceneContext {
    /// The painting to show and whether it carries the weather's sky:
    /// the weather's own version first, then the clear-sky one.
    public func painting() -> ScenePainting? {
        if let name = weatherAssetName, let image = ScenePaintings.image(named: name) {
            return ScenePainting(image: image, carriesSky: paintedSky?.carriesSky ?? false)
        }
        return ScenePaintings.image(named: assetName).map { ScenePainting(image: $0, carriesSky: false) }
    }
}

/// The one loader of the scene paintings (`scene-<season>-<phase>[-<weather>]`),
/// for both apps. The JPGs live once, in `Sources/OrchestratorWeather/Resources/Paintings/`:
/// - the iPhone app copies that folder into its bundle (`project.yml`, a folder resource),
/// - the Mac `.app` copies it into `Contents/Resources/` (Makefile),
/// - `swift run` and the tests read SwiftPM's bundle (`Bundle.module`).
///
/// A file may carry its resolution (`-1k`, `-2k`; `Tools/paintings.py`
/// names Grok's pictures so): `scene-autumn-day-rain` finds
/// `scene-autumn-day-rain-1k.jpg`.
/// The iPhone widget has no `Paintings` folder; it falls back to its own
/// asset catalog's 1024 px copies by the same names.
public enum ScenePaintings {
    public static func image(named name: String) -> CGImage? {
        if let cached = cache.object(forKey: name as NSString) { return cached }
        var image: CGImage?
        if let url = url(named: name), let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            // Decoded now, once, rather than on every draw.
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        #if canImport(UIKit)
        if image == nil { image = UIImage(named: name)?.cgImage }
        #endif
        guard let image else { return nil }
        cache.setObject(image, forKey: name as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    /// The painting's file, with or without its resolution suffix.
    public static func url(named name: String) -> URL? {
        guard let folder = folder else { return nil }
        for file in [name, name + "-2k", name + "-1k"] {
            let url = folder.appendingPathComponent(file + ".jpg")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// The app's `Paintings` folder; SwiftPM's bundle only after a miss,
    /// because its accessor traps when that bundle isn't there.
    public static let folder: URL? = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Paintings", isDirectory: true),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        #if SWIFT_PACKAGE
        let url = Bundle.module.resourceURL?.appendingPathComponent("Paintings", isDirectory: true)
        return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        #else
        return nil
        #endif
    }()

    /// A few pages' worth (each painting is ~8 MB decoded).
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()
}
