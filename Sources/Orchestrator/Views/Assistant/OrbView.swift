import MetalKit
import OrchestratorCore
import QuartzCore
import SwiftUI

/// Liquid-glass orb (vendored from https://github.com/LerSent001/orb) shown
/// while the assistant is capturing voice or speaking. The Metal shader in
/// `OrbShaderSource.swift` is runtime-compiled once (see `OrbPipeline.warmUp`)
/// and driven by a 128-float uniform buffer whose layout mirrors the
/// upstream `orb-uniforms.ts`. Audio level modulates speed / contour deform /
/// edge glow / exposure so the orb visibly "hears" and "talks".
enum OrbMode {
    /// Mic capture — the upstream "siri" preset (rainbow).
    case listening
    /// TTS playback — the upstream "voiceWave" preset (magenta).
    case speaking
}

/// A minimal mirror of the upstream `OrbParams` covering the two presets we
/// ship. Values copied verbatim from `src/presets.ts`.
struct OrbPreset {
    var speed: Float
    var radius: Float
    var zoom: Float
    var warp: Float
    var ridgeAmt: Float
    var sharp: Float
    var shade: Float
    var sheen: Float
    var gloss: Float
    var shellMidAlpha: Float
    var shellEdgeAlpha: Float
    var exposure: Float
    var styleFlowIndex: Float
    var edgeSoftness: Float
    var edgeGlow: Float
    var glassEnabled: Float
    var glassOpacity: Float
    var contourDeform: Float
    var bandDensity: Float
    var chromaticShift: Float
    var metalScale: Float
    var metalStretch: Float
    var metalAngle: Float
    var metalOffset: Float
    var metalPhase: Float
    var metalEvolution: Float
    var metalRoughness: Float
    var metalDepth: Float
    /// colorA, colorB, colorC, colorD, highlight, shellInner, shellMid,
    /// shellEdge, sheen, spec, canvas, glow — in uniform order.
    var colors: [String]

    static let siri = OrbPreset(
        speed: 0.82, radius: 0.72, zoom: 0.36, warp: 3.2, ridgeAmt: 0.5,
        sharp: 2.2, shade: 0.12, sheen: 0.28, gloss: 0.24,
        shellMidAlpha: 0.18, shellEdgeAlpha: 0.18, exposure: 2,
        styleFlowIndex: 9, edgeSoftness: 0.005, edgeGlow: 0,
        glassEnabled: 1, glassOpacity: 0.44, contourDeform: 0,
        bandDensity: 2, chromaticShift: 0.42, metalScale: 0.77,
        metalStretch: 0.23, metalAngle: 65, metalOffset: 0, metalPhase: 0,
        metalEvolution: 1, metalRoughness: 0.22, metalDepth: 0.25,
        colors: [
            "#FFD86B", "#82F4FF", "#FF7BD5", "#8E6CFF",
            "#FFFFFF", "#FFFFFF", "#9BF4FF", "#C5A9FF",
            "#EAF4FF", "#DCEAFF", "#030409", "#956CFF",
        ]
    )

    static let voiceWave = OrbPreset(
        speed: 0.95, radius: 0.7, zoom: 0.36, warp: 2.6, ridgeAmt: 0.46,
        sharp: 2.2, shade: 0.08, sheen: 0.22, gloss: 0.36,
        shellMidAlpha: 0.18, shellEdgeAlpha: 0.2, exposure: 1.35,
        styleFlowIndex: 19, edgeSoftness: 0.005, edgeGlow: 0,
        glassEnabled: 1, glassOpacity: 0.48, contourDeform: 0.1,
        bandDensity: 2, chromaticShift: 0.42, metalScale: 0.77,
        metalStretch: 0.23, metalAngle: 65, metalOffset: 0, metalPhase: 0,
        metalEvolution: 1, metalRoughness: 0.22, metalDepth: 0.25,
        colors: [
            "#09030E", "#CE2CCB", "#FF5C71", "#7B53FF",
            "#FFD9F0", "#FFFFFF", "#E48BFF", "#FF7890",
            "#FFF1FA", "#E7D9FF", "#020105", "#CE2CCB",
        ]
    )

    /// Palette stops the upstream editor always appends (used by some flow
    /// styles); paletteCount stays 0 like the upstream export.
    private static let paletteStops = [
        "#F7FBFF", "#EFF6FD", "#E0EEF9", "#D4E6F7", "#BBD5F3", "#A6C7F0",
        "#87B0EB", "#6F9EE8", "#6F9EE8", "#6F9EE8", "#6F9EE8", "#6F9EE8",
    ]

    /// 128-float uniform seed matching the MSL `Uniforms` struct. Layout is
    /// the upstream `writeOrbUniforms`: [0]=w [1]=h [2]=t, scalars from 3,
    /// float4 colors from index 32.
    func uniformSeed() -> [Float] {
        var u = [Float](repeating: 0, count: 128)
        let scalars: [Float] = [
            speed, radius, zoom, warp, ridgeAmt, sharp, shade, sheen, gloss,
            shellMidAlpha, shellEdgeAlpha, exposure, styleFlowIndex,
            edgeSoftness, edgeGlow, 0 /* paletteCount */, glassEnabled,
            glassOpacity, contourDeform, bandDensity, chromaticShift,
            metalScale, metalStretch, metalAngle, metalOffset, metalPhase,
            metalEvolution, metalRoughness, metalDepth,
        ]
        for (i, v) in scalars.enumerated() { u[3 + i] = v }
        for (i, hex) in (colors + Self.paletteStops).enumerated() {
            let (r, g, b) = Self.rgb(hex)
            let base = 32 + i * 4
            u[base] = r; u[base + 1] = g; u[base + 2] = b; u[base + 3] = 1
        }
        return u
    }

    private static func rgb(_ hex: String) -> (Float, Float, Float) {
        var value: UInt64 = 0
        Scanner(string: String(hex.dropFirst())).scanHexInt64(&value)
        return (
            Float((value >> 16) & 0xFF) / 255,
            Float((value >> 8) & 0xFF) / 255,
            Float(value & 0xFF) / 255
        )
    }
}

/// Compile-once cache for the orb's Metal pipeline. Runtime-compiling the
/// 62KB MSL source takes ~100–300ms — never do it on the render path.
/// `warmUp()` is fired from the Assistant screen's activation so the
/// pipeline is ready before the first mic tap.
enum OrbPipeline {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (MTLDevice, MTLRenderPipelineState)?
    nonisolated(unsafe) private static var building = false
    nonisolated(unsafe) private static var failed = false

    static func warmUp() {
        lock.lock()
        let shouldBuild = cached == nil && !building && !failed
        if shouldBuild { building = true }
        lock.unlock()
        guard shouldBuild else { return }
        Task.detached(priority: .utility) {
            finishBuild(build())
        }
    }

    /// Synchronous cache write (NSLock is not async-safe to hold across
    /// suspension points; there are none here, but the compiler can only
    /// see that in a sync function).
    private static func finishBuild(_ result: (MTLDevice, MTLRenderPipelineState)?) {
        lock.lock()
        cached = result
        building = false
        if result == nil { failed = true }
        lock.unlock()
    }

    /// Cached pipeline, or nil while the warm-up compile is still running
    /// (the view retries on subsequent frames) or after a hard failure.
    static func pipeline() -> (MTLDevice, MTLRenderPipelineState)? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    private static func build() -> (MTLDevice, MTLRenderPipelineState)? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        do {
            let library = try device.makeLibrary(source: OrbShader.source, options: nil)
            guard let vertex = library.makeFunction(name: "vs_main"),
                  let fragment = library.makeFunction(name: "fs_main") else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            descriptor.colorAttachments[0].isBlendingEnabled = true
            // Shader output is premultiplied (patched in OrbShaderSource) —
            // blend with .one so the rim composites cleanly over the
            // transparent clear color and the layer beneath.
            descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return (device, try device.makeRenderPipelineState(descriptor: descriptor))
        } catch {
            return nil
        }
    }
}

/// MTKView delegate driving the orb. Draw callbacks arrive on the main
/// thread (default MTKView threading), so `mode` / `targetLevel` writes
/// from SwiftUI's update path need no synchronization.
final class OrbRenderer: NSObject, MTKViewDelegate {
    var mode: OrbMode = .listening {
        didSet { if mode != oldValue { seed = Self.seed(for: mode) } }
    }
    /// Raw audio level 0…1 from the caller; smoothed per-frame with fast
    /// attack / slow release so the orb breathes rather than flickers.
    var targetLevel: Float = 0

    private var commandQueue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private let startedAt = CACurrentMediaTime()
    private var seed: [Float]
    private var uniforms: [Float]
    private var smoothed: Float = 0

    private static let siriSeed = OrbPreset.siri.uniformSeed()
    private static let voiceWaveSeed = OrbPreset.voiceWave.uniformSeed()
    private static func seed(for mode: OrbMode) -> [Float] {
        mode == .listening ? siriSeed : voiceWaveSeed
    }

    init(mode: OrbMode) {
        self.mode = mode
        self.seed = Self.seed(for: mode)
        self.uniforms = self.seed
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        if pipeline == nil {
            guard let (device, state) = OrbPipeline.pipeline() else { return }
            view.device = device
            pipeline = state
            commandQueue = device.makeCommandQueue()
        }
        guard let pipeline, let commandQueue,
              view.drawableSize.width > 0, view.drawableSize.height > 0,
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        else { return }

        let level = max(0, min(1, targetLevel))
        smoothed += (level - smoothed) * (level > smoothed ? 0.35 : 0.06)

        uniforms = seed
        uniforms[0] = Float(view.drawableSize.width)
        uniforms[1] = Float(view.drawableSize.height)
        uniforms[2] = Float(CACurrentMediaTime() - startedAt)
        // Audio reactivity: churn faster, deform, glow, and brighten with
        // the live level. Indices per the upstream uniform layout.
        uniforms[3] = seed[3] * (1 + 3.5 * smoothed)          // speed
        uniforms[4] = min(0.92, seed[4] * (1 + 0.12 * smoothed)) // radius
        uniforms[14] = seed[14] * (1 + 0.45 * smoothed)        // exposure
        uniforms[17] = seed[17] + 0.6 * smoothed             // edgeGlow
        uniforms[21] = seed[21] + 0.2 * smoothed             // contourDeform

        encoder.setRenderPipelineState(pipeline)
        uniforms.withUnsafeBytes { bytes in
            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

/// Transparent MTKView host: the fragment shader emits alpha 0 outside the
/// sphere, so with a clear (0,0,0,0) background the orb floats over
/// whatever is behind it.
struct LiquidOrbView: NSViewRepresentable {
    var mode: OrbMode
    var level: Float

    func makeCoordinator() -> OrbRenderer { OrbRenderer(mode: mode) }

    func makeNSView(context: Context) -> MTKView {
        OrbPipeline.warmUp()
        // A device is required up front — without one MTKView's internal
        // display link never fires and `draw(in:)` is never called.
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.wantsLayer = true
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.mode = mode
        context.coordinator.targetLevel = level
    }
}
