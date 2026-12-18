import CoreImage
import Foundation

/// The transitions ported from gl-transitions (MIT), as Core Image Metal kernels in
/// `Resources/VideoKernels.metallib`, made by `scripts/build-video-kernels.sh` (which also writes
/// `VideoTransitions.txt`: each name in `edit.json` and its kernel).
public enum VideoKernels {
    /// This module's resources. In the app (and `orc`, whose `Bundle.main` is the app) they are copied to
    /// `Contents/Resources` (`make app`); `Bundle.module` alone falls back to the build folder, which only
    /// exists on the Mac that built it, and traps elsewhere.
    static let bundle: Bundle? = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Orchestrator_OrchestratorVideo.bundle"),
           let bundle = Bundle(url: url) { return bundle }
        let module = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Orchestrator_OrchestratorVideo.bundle")
        if let bundle = Bundle(url: module) { return bundle }
        return Bundle(url: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Resources"))
    }()

    /// Name in `edit.json` → kernel function.
    public static let functions: [String: String] = {
        guard let url = bundle?.url(forResource: "VideoTransitions", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            if parts.count == 2 { out[String(parts[0])] = String(parts[1]) }
        }
        return out
    }()

    public static var names: [String] { functions.keys.sorted() }

    private static let library: Data? = bundle?.url(forResource: "VideoKernels", withExtension: "metallib").flatMap { try? Data(contentsOf: $0) }
    /// Which kernels these are, for the render cache's keys (`VideoSegments`).
    static let stamp: String = { "\(library?.count ?? 0)-\(library.map { $0.reduce(into: UInt64(1469598103934665603)) { $0 = ($0 ^ UInt64($1)) &* 1099511628211 } } ?? 0)" }()
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kernels: [String: CIKernel] = [:]
    nonisolated(unsafe) public private(set) static var failures: [String: String] = [:]

    static func kernel(_ name: String) -> CIKernel? {
        guard let function = functions[name], let library else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let made = kernels[name] { return made }
        do {
            let made = try CIKernel(functionName: function, fromMetalLibraryData: library)
            kernels[name] = made
            return made
        } catch {
            failures[name] = "\(error)"
            return nil
        }
    }

    /// `from` turning into `to` at `progress` (0…1), both drawn on the whole canvas.
    static func transition(_ name: String, from: CIImage, to: CIImage, progress: Double, canvas: CGRect) -> CIImage? {
        guard let kernel = kernel(name) else { return nil }
        let a = from.cropped(to: canvas), b = to.cropped(to: canvas)
        return kernel.apply(extent: canvas, roiCallback: { _, _ in canvas },
                            arguments: [a, b, Float(progress), Float(canvas.width / canvas.height), CIVector(x: canvas.width, y: canvas.height)])
    }

    // MARK: Blend modes

    /// How a layer mixes with what is under it: `blend` in `edit.json` → Core Image filter.
    public static let blends: [String: String] = [
        "multiply": "CIMultiplyBlendMode", "screen": "CIScreenBlendMode", "overlay": "CIOverlayBlendMode",
        "soft-light": "CISoftLightBlendMode", "hard-light": "CIHardLightBlendMode", "add": "CIAdditionCompositing",
        "lighten": "CILightenBlendMode", "darken": "CIDarkenBlendMode", "difference": "CIDifferenceBlendMode",
        "exclusion": "CIExclusionBlendMode", "color-dodge": "CIColorDodgeBlendMode", "color-burn": "CIColorBurnBlendMode",
        "hue": "CIHueBlendMode", "saturation": "CISaturationBlendMode", "color": "CIColorBlendMode",
        "luminosity": "CILuminosityBlendMode",
    ]

    static func blend(_ mode: String, _ picture: CIImage, over base: CIImage) -> CIImage? {
        guard let filter = blends[mode].flatMap(CIFilter.init(name:)) else { return nil }
        filter.setValue(picture, forKey: kCIInputImageKey)
        filter.setValue(base, forKey: kCIInputBackgroundImageKey)
        return filter.outputImage?.cropped(to: base.extent)
    }
}
