// The settings and the renderer, shared by the wallpaper app (main.swift) and the screen saver (Saver/).
import AppKit
import simd
import Metal
import QuartzCore
import ImageIO
import UniformTypeIdentifiers

struct Uniforms {
    var time: Float
    var aspect: Float
    var heightPx: Float
    var count: UInt32
}

// Settings, chosen from the menu bar and kept in UserDefaults.
let fpsChoices = [15, 20, 24, 30, 60, 120]
let particleChoices = [50_000, 80_000, 110_000, 150_000, 200_000]
let maxCreatures = 500
let gliderChoices = [3, 6, 12, 24, 48, 96]
func storedInt(_ key: String, _ def: Int) -> Int {
    let v = flowDefaults.integer(forKey: key)
    return v > 0 ? v : def
}
var particleCount = Int(ProcessInfo.processInfo.environment["FLOW_N"] ?? "") ?? storedInt("particles", 110_000)

enum Scene: Int, CaseIterable {
    case flow = 1, galaxy, blackHole, nebula, california, quasar, lenia, aquarium, seabed
    var title: String { ["", "Particle Flow", "Milky Way Galaxy", "Black Hole", "Horsehead Nebula", "California Nebula", "Quasar", "Lenia", "Reef Aquarium", "Sea Floor"][rawValue] }
    var vertexFunction: String { ["", "particleVertex", "galaxyVertex", "blackholeVertex", "nebulaVertex", "californiaVertex", "quasarVertex", "", "", ""][rawValue] }
    var key: String { ["", "flow", "galaxy", "blackhole", "nebula", "california", "quasar", "lenia", "aquarium", "seabed"][rawValue] }
    /// The share of the particles, counted from the first, that are dots; the rest are haze.
    var hazeStart: Double { [0, 0.993, 0.98, 0.97, 0.972, 0.975, 0.965, 1, 1, 1][rawValue] }
    /// The nebulae have so much haze that it gets its own small, slowly refreshed layer.
    /// Lenia is a simulation drawn as a picture, not particles.
    var particles: Bool { self != .lenia && self != .aquarium && self != .seabed }
    var hazeLayer: Bool { self == .nebula || self == .california || self == .quasar }
    var clear: MTLClearColor {
        switch self {
        case .flow: return MTLClearColor(red: 0.012, green: 0.006, blue: 0.022, alpha: 1)
        case .galaxy: return MTLClearColor(red: 0.004, green: 0.005, blue: 0.012, alpha: 1)
        case .blackHole: return MTLClearColor(red: 0.006, green: 0.008, blue: 0.012, alpha: 1)
        case .nebula: return MTLClearColor(red: 0.004, green: 0.012, blue: 0.020, alpha: 1)
        case .california: return MTLClearColor(red: 0.003, green: 0.012, blue: 0.018, alpha: 1)
        case .quasar: return MTLClearColor(red: 0.006, green: 0.004, blue: 0.016, alpha: 1)
        case .lenia: return MTLClearColor(red: 0.004, green: 0.005, blue: 0.016, alpha: 1)
        case .aquarium: return MTLClearColor(red: 0.03, green: 0.17, blue: 0.30, alpha: 1)
        case .seabed: return MTLClearColor(red: 0.02, green: 0.20, blue: 0.30, alpha: 1)
        }
    }
}
/// How many creatures each screen's Lenia world holds (kept under its first name, "gliders").
var gliderCount = Int(ProcessInfo.processInfo.environment["FLOW_GLIDERS"] ?? "") ?? storedInt("gliders", 12)
/// Which kind of Lenia creature: an index into `leniaSpecies`.
var leniaType = min(leniaSpecies.count - 1, (Int(ProcessInfo.processInfo.environment["FLOW_LENIA"] ?? "") ?? storedInt("leniaType", 1)) - 1)
/// Lenia setups: 1 a population kept at the chosen number; 2 soup, creatures and random matter left to grow.
var leniaSoup = (Int(ProcessInfo.processInfo.environment["FLOW_LENIA_SETUP"] ?? "") ?? storedInt("leniaSetup", 1)) == 2
var leniaShuffle = flowDefaults.bool(forKey: "leniaShuffle")
var scene = Scene(rawValue: storedInt("scene", 1)) ?? .flow
var framesPerSecond = Int(ProcessInfo.processInfo.environment["FLOW_FPS"] ?? "") ?? storedInt("fps", 20)

// MARK: - Renderer

final class Renderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    var pipelines: [Scene: MTLRenderPipelineState] = [:]
    var hazePipelines: [Scene: MTLRenderPipelineState] = [:]
    var blit: MTLRenderPipelineState!
    var hazeTextures: [String: MTLTexture] = [:]
    var hazeDrawn: [String: (scene: Scene, count: Int, time: Double)] = [:]   // what each haze layer holds
    let hazeFormat = MTLPixelFormat.rgba16Float
    let start = CACurrentMediaTime()
    var leniaStep: MTLRenderPipelineState!
    var leniaView: MTLRenderPipelineState!
    var lenias: [String: Lenia] = [:]
    var aq: [String: MTLRenderPipelineState] = [:]
    var tanks: [String: Aquarium] = [:]
    var sb: [String: MTLRenderPipelineState] = [:]
    var seabeds: [String: Seabed] = [:]
    /// Lets go of the sea floor: see Seabed.forget.
    func forgetSeabed() {
        guard !seabeds.isEmpty || Seabed.sand != nil else { return }
        seabeds.removeAll(); seabedTargets.removeAll(); shoalPass = nil
        Seabed.forget()
    }
    var depthIgnored: MTLDepthStencilState!, depthTested: MTLDepthStencilState!, depthSame: MTLDepthStencilState!, depthBehind: MTLDepthStencilState!, depthCover: MTLDepthStencilState!
    let layerFormat: MTLPixelFormat

    init(device: MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        layerFormat = pixelFormat
        guard let q = device.makeCommandQueue() else { throw NSError(domain: "flow", code: 1) }
        queue = q
        let lib = try device.makeLibrary(source: shaderSource + sceneShaderSource + nebulaShaderSource + quasarShaderSource + leniaShaderSource + aquariumShaderSource + seabedShaderSource, options: { let o = MTLCompileOptions(); o.preserveInvariance = true; return o }())
        /// `weather`: for the shaders built once for each kind of weather (see sbWindy): 1 for a swell, 2 for rain, 4 for breaking waves, 8 for a high swell.
        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, blend: Bool = true, over: Bool = false, depth: Bool = false, kept: Bool = false, weather: Int? = nil) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vertex)
            if let weather {
                let values = MTLFunctionConstantValues()
                var flags = [weather & 1 != 0, weather & 2 != 0, weather & 4 != 0, weather & 8 != 0]
                values.setConstantValues(&flags, type: .bool, range: 0..<4)
                d.fragmentFunction = try lib.makeFunction(name: fragment, constantValues: values)
            } else {
                d.fragmentFunction = lib.makeFunction(name: fragment)
            }
            if depth { d.depthAttachmentPixelFormat = .depth32Float }
            let ca = d.colorAttachments[0]!
            ca.pixelFormat = format
            ca.isBlendingEnabled = blend
            ca.rgbBlendOperation = .add
            ca.alphaBlendOperation = .add
            ca.sourceRGBBlendFactor = .one
            ca.destinationRGBBlendFactor = .one
            ca.sourceAlphaBlendFactor = .one
            ca.destinationAlphaBlendFactor = .one
            if kept {       // the kept scenery has two pictures (see sbKeep)
                d.colorAttachments[1].pixelFormat = format
            }
            if over {       // laid over what is there (colours already multiplied by their alpha), not added to it
                ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
                ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        for sc in Scene.allCases where sc.particles {
            pipelines[sc] = try pipeline(sc.vertexFunction, "particleFragment", pixelFormat)
            hazePipelines[sc] = try pipeline(sc.vertexFunction, "particleFragment", hazeFormat)
        }
        blit = try pipeline("blitVertex", "blitFragment", pixelFormat)
        leniaStep = try pipeline("blitVertex", "leniaStep", .rg16Float, blend: false)
        leniaView = try pipeline("blitVertex", "leniaView", pixelFormat, blend: false)
        sb["caustic"] = try pipeline("sbCausticVertex", "sbCausticFragment", .r16Float)
        sb["causticSplit"] = try pipeline("blitVertex", "sbCausticSplit", .rgba16Float, blend: false)
        sb["shafts"] = try pipeline("blitVertex", "sbShafts", .r16Float, blend: false)
        sb["shaftSoft"] = try pipeline("blitVertex", "sbShaftSoft", .r16Float, blend: false)
        sb["breakers"] = try pipeline("blitVertex", "sbBreakerMap", .r16Float, blend: false)
        sb["foam"] = try pipeline("blitVertex", "sbFoam", .rgba16Float, blend: false)
        sb["rings"] = try pipeline("blitVertex", "sbRainTile", .rg16Float, blend: false)
        do {
            let d = MTLRenderPipelineDescriptor()                // the bubbles under the rain: eight layers at once
            d.vertexFunction = lib.makeFunction(name: "blitVertex")
            d.fragmentFunction = lib.makeFunction(name: "sbPlumeTile")
            for i in 0..<8 { d.colorAttachments[i].pixelFormat = .r8Unorm }
            sb["plumes"] = try device.makeRenderPipelineState(descriptor: d)
        }
        sb["foamSoft"] = try pipeline("blitVertex", "sbFoamSoft", .rgba16Float, blend: false)
        for weather in 0..<16 {
            sb["sky\(weather)"] = try pipeline("sbFarVertex", "sbSky", pixelFormat, blend: false, depth: true, weather: weather)
        }
        for weather in [0, 4] {        // what lies under the water only knows whether rollers pass over it
            sb["scenery\(weather)"] = try pipeline("sbFarVertex", "sbScenery", pixelFormat, blend: false, depth: true, weather: weather)
            sb["soft\(weather)"] = try pipeline("sbSoftVertex", "sbSoftFragment", pixelFormat, blend: false, depth: true, weather: weather)
            sb["plant\(weather)"] = try pipeline("sbPlantVertex", "sbPlantFragment", pixelFormat, blend: false, depth: true, weather: weather)
            sb["fish\(weather)"] = try pipeline("sbFishVertex", "sbFishFragment", pixelFormat, over: true, depth: true, weather: weather)
        }
        sb["smooth"] = try pipeline("blitVertex", "sbSmooth", pixelFormat, blend: false)
        sb["copy"] = try pipeline("blitVertex", "blitFragment", pixelFormat, blend: false)
        let cv = MTLRenderPipelineDescriptor()       // marks what is under a window as nearer than anything: nothing is drawn there
        cv.vertexFunction = lib.makeFunction(name: "blitVertex")
        cv.fragmentFunction = lib.makeFunction(name: "blitFragment")
        cv.depthAttachmentPixelFormat = .depth32Float
        cv.colorAttachments[0].pixelFormat = pixelFormat
        cv.colorAttachments[0].writeMask = []
        sb["cover"] = try device.makeRenderPipelineState(descriptor: cv)
        do {
            let d = MTLRenderPipelineDescriptor()                // the fish's shadows: depth only
            d.vertexFunction = lib.makeFunction(name: "sbFishShadowVertex")
            d.depthAttachmentPixelFormat = .depth16Unorm
            sb["shoalShadow"] = try device.makeRenderPipelineState(descriptor: d)
        }
        sb["terrain"] = try pipeline("sbTerrainVertex", "sbTerrainFragment", .rgba16Float, blend: false, depth: true, kept: true)
        sb["rock"] = try pipeline("sbRockVertex", "sbRockFragment", .rgba16Float, blend: false, depth: true, kept: true)
        sb["coral"] = try pipeline("sbRockVertex", "sbCoralFragment", .rgba16Float, blend: false, depth: true, kept: true)
        do {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "sbRockVertex")
            d.fragmentFunction = lib.makeFunction(name: "sbRockDepth")
            d.depthAttachmentPixelFormat = .depth32Float
            for i in 0..<2 {
                d.colorAttachments[i].pixelFormat = .rgba16Float
                d.colorAttachments[i].writeMask = []
            }
            sb["rockDepth"] = try device.makeRenderPipelineState(descriptor: d)
        }
        let sd = MTLRenderPipelineDescriptor()                 // the shadow picture: depth only
        sd.vertexFunction = lib.makeFunction(name: "sbRockShadowVertex")
        sd.depthAttachmentPixelFormat = .depth16Unorm
        sb["shadow"] = try device.makeRenderPipelineState(descriptor: sd)
        let behind = MTLDepthStencilDescriptor()
        behind.depthCompareFunction = .always
        behind.isDepthWriteEnabled = false
        depthIgnored = device.makeDepthStencilState(descriptor: behind)
        let solid = MTLDepthStencilDescriptor()
        solid.depthCompareFunction = .less
        solid.isDepthWriteEnabled = true
        depthTested = device.makeDepthStencilState(descriptor: solid)
        let same = MTLDepthStencilDescriptor()
        same.depthCompareFunction = .lessEqual
        same.isDepthWriteEnabled = false
        depthSame = device.makeDepthStencilState(descriptor: same)
        let under = MTLDepthStencilDescriptor()         // only where something nearer has been drawn: for what fills in the kept scenery
        under.depthCompareFunction = .greater
        under.isDepthWriteEnabled = false
        depthBehind = device.makeDepthStencilState(descriptor: under)
        let cover = MTLDepthStencilDescriptor()
        cover.depthCompareFunction = .always
        cover.isDepthWriteEnabled = true
        depthCover = device.makeDepthStencilState(descriptor: cover)
        aq["backdrop"] = try pipeline("blitVertex", "aqBackdrop", pixelFormat, blend: false)
        aq["pebble"] = try pipeline("aqPebbleVertex", "aqPebbleFragment", pixelFormat, over: true)
        aq["caustic"] = try pipeline("blitVertex", "aqCaustic", hazeFormat, blend: false)
        aq["composite"] = try pipeline("blitVertex", "aqComposite", pixelFormat, over: true)
        aq["petal"] = try pipeline("aqPetalVertex", "aqPetalFragment", pixelFormat, over: true)
        aq["fish"] = try pipeline("aqFishVertex", "aqFishFragment", pixelFormat, over: true)
        aq["bubble"] = try pipeline("aqBubbleVertex", "aqBubbleFragment", pixelFormat, over: true)
    }

    /// The quarter-size picture the haze is drawn into, one per screen size.
    func hazeTexture(width: Int, height: Int) -> MTLTexture? {
        let key = "\(width)x\(height)"
        if let t = hazeTextures[key] { return t }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: hazeFormat, width: width, height: height, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .private
        let t = device.makeTexture(descriptor: td)
        hazeTextures[key] = t
        return t
    }

    /// Draws one frame into `pass`. The dots are drawn at full size. In the nebulae the haze,
    /// large soft sprites that cover the screen many times over, is drawn into a layer a
    /// quarter of the size and laid over the dots: it is blurred anyway, and costs a
    /// sixteenth. It moves slowly, so the layer is redrawn only ten times a second.
    func encode(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor, size: CGSize, time: Double, scene: Scene = scene) {
        if scene == .lenia { encodeLenia(cmd, pass: pass, size: size, time: time); return }
        if scene == .aquarium { encodeAquarium(cmd, pass: pass, size: size, time: time); return }
        if scene == .seabed { encodeSeabed(cmd, pass: pass, size: size, time: time); return }
        let n = particleCount
        // the shaders get time as a 32-bit float; wrap it every 4 hours so it keeps
        // millisecond precision however long the wallpaper runs
        var u = Uniforms(time: Float(time.truncatingRemainder(dividingBy: 14_400) + 400), aspect: Float(size.width / size.height),
                         heightPx: Float(size.height), count: UInt32(n))
        var dots = n
        var layer: MTLTexture?
        if scene.hazeLayer {
            let hw = max(1, Int(size.width) / 4), hh = max(1, Int(size.height) / 4)
            let key = "\(hw)x\(hh)"
            dots = min(n, max(0, Int((scene.hazeStart * Double(n) - 0.5).rounded(.up))))
            layer = hazeTexture(width: hw, height: hh)
            let have = hazeDrawn[key]
            let fresh = have.map { $0.scene == scene && $0.count == n && abs(time - $0.time) < 0.1 } ?? false
            if !fresh, let layer, let pipeline = hazePipelines[scene] {
                let hp = MTLRenderPassDescriptor()
                hp.colorAttachments[0].texture = layer
                hp.colorAttachments[0].loadAction = .clear
                hp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                hp.colorAttachments[0].storeAction = .store
                if let enc = cmd.makeRenderCommandEncoder(descriptor: hp) {
                    if n > dots {
                        var hu = u
                        hu.heightPx = Float(hh)
                        enc.setRenderPipelineState(pipeline)
                        enc.setVertexBytes(&hu, length: MemoryLayout<Uniforms>.stride, index: 0)
                        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n - dots, baseInstance: dots)
                    }
                    enc.endEncoding()
                    hazeDrawn[key] = (scene, n, time)
                }
            }
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = scene.clear
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass), let pipeline = pipelines[scene] else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        if dots > 0 { enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: dots) }
        if let layer {
            enc.setRenderPipelineState(blit)
            enc.setFragmentTexture(layer, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
    }

    /// Draws the sea floor: the caustic pattern for this moment, the shafts of light, then the view.
    static let skip = ProcessInfo.processInfo.environment["FLOW_SKIP"] ?? ""       // passes left out, to measure the others
    static let lodLog = ProcessInfo.processInfo.environment["FLOW_DEBUG"] == "lod"
    var seabedTargets: [ObjectIdentifier: MTLRenderPassDescriptor] = [:]
    private var shoalPass: MTLRenderPassDescriptor?
    /// The parts of the screen about to be drawn that show between the windows over it, and the parts under them (in
    /// pixels), when only what shows needs drawing: the rest keeps the picture it had. nil: all of it.
    var open: (show: [MTLScissorRect], hide: [MTLScissorRect])?

    /// A screen with windows over it (`covers`), cut into the rectangles that show and the ones that do not.
    static func parts(width: Int, height: Int, covers: [MTLScissorRect]) -> (show: [MTLScissorRect], hide: [MTLScissorRect]) {
        var edges = Set([0, height])
        for c in covers { edges.insert(min(max(c.y, 0), height)); edges.insert(min(max(c.y + c.height, 0), height)) }
        let rows = edges.sorted()
        var show: [MTLScissorRect] = [], hide: [MTLScissorRect] = []
        func add(_ list: inout [MTLScissorRect], _ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int) {
            // (one with the rectangle right above it, when they are as wide)
            if let i = list.firstIndex(where: { $0.x == x0 && $0.width == x1 - x0 && $0.y + $0.height == y0 }) { list[i].height += y1 - y0 }
            else { list.append(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) }
        }
        for (y0, y1) in zip(rows, rows.dropFirst()) where y1 > y0 {
            let spans = covers.filter { $0.y <= y0 && $0.y + $0.height >= y1 }.map { (max($0.x, 0), min($0.x + $0.width, width)) }
                .filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }
            var x = 0
            for sp in spans where sp.1 > x {
                if sp.0 > x { add(&show, x, sp.0, y0, y1) }
                add(&hide, max(sp.0, x), sp.1, y0, y1)
                x = sp.1
            }
            if x < width { add(&show, x, width, y0, y1) }
        }
        return (show, hide)
    }
    func encodeSeabed(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor, size: CGSize, time: Double) {
        let key = "\(Int(size.width))x\(Int(size.height))"
        if seabeds[key] == nil { seabeds[key] = Seabed(device: device, width: Int(size.width), height: Int(size.height)) }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = Scene.seabed.clear
        guard let bed = seabeds[key], let sand = Seabed.sand, let sandNormal = Seabed.sandNormal else { cmd.makeRenderCommandEncoder(descriptor: pass)?.endEncoding(); return }
        if Renderer.skip.contains("x") { cmd.makeRenderCommandEncoder(descriptor: pass)?.endEncoding(); return }      // nothing but a cleared screen
        var u = Uniforms(time: Float(time.truncatingRemainder(dividingBy: 14_400) + 400), aspect: Float(size.width / size.height),
                         heightPx: Float(size.height), count: 0)
        func target(_ t: MTLTexture) -> MTLRenderPassDescriptor {
            if let p = seabedTargets[ObjectIdentifier(t)] { return p }       // made once for each picture drawn into
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = t
            p.colorAttachments[0].loadAction = .clear
            p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            p.colorAttachments[0].storeAction = .store
            seabedTargets[ObjectIdentifier(t)] = p
            return p
        }
        // the light of the hour; where it comes from moves in steps, as the shadow picture is drawn anew for each
        let skip = Renderer.skip
        // (the light itself in steps too, too fine to see, so the kept scenery is not drawn anew for every frame)
        let now = seabedSunHour(), hour = seabedHour == -2 ? now : (now * 120).rounded() / 120
        var sceneData = seabedScene.uniforms(hour: hour, base: seabedUniforms)
        sceneData[8] = SIMD4(seabedScene.light(hour: (now * (seabedHour == -2 ? 12 : 30)).rounded() / (seabedHour == -2 ? 12 : 30)).from, sceneData[8].w)
        sceneData[14].x = u.time
        let sceneBytes = sceneData.count * MemoryLayout<SIMD4<Float>>.stride
        // What is the same on every screen (the caustics, the breakers, the rain, the fishes' shadows) is drawn once
        // for a moment: a screen drawn within most of a frame of another uses what was drawn for that one.
        if Seabed.common == nil { Seabed.common = bed }
        let common = Seabed.common ?? bed
        let fresh = Seabed.commonAt.map { abs($0 - u.time) >= 0.75 / Float(max(framesPerSecond, 1)) } ?? true
        if fresh { Seabed.commonAt = u.time }
        // Only what shows between the windows, when the screen is partly covered (and its picture is whole so far).
        let parts = bed.frameWhole && !skip.contains("m") && sb["smooth"] != nil && sb["copy"] != nil ? self.open : nil
        let open = parts?.show
        func scissor(_ r: MTLScissorRect, in t: MTLTexture, pad: Int) -> MTLScissorRect? {
            let sx = Double(t.width) / Double(size.width), sy = Double(t.height) / Double(size.height)
            let x0 = max(Int((Double(r.x) * sx).rounded(.down)) - pad, 0), y0 = max(Int((Double(r.y) * sy).rounded(.down)) - pad, 0)
            let x1 = min(Int((Double(r.x + r.width) * sx).rounded(.up)) + pad, t.width), y1 = min(Int((Double(r.y + r.height) * sy).rounded(.up)) + pad, t.height)
            return x1 > x0 && y1 > y0 ? MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : nil
        }
        /// Draws over each part that shows (`pad`: so many pixels more to every side, for what is blurred after).
        func each(_ enc: MTLRenderCommandEncoder, in t: MTLTexture, pad: Int = 0, _ draw: () -> Void) {
            guard let open else { draw(); return }
            for r in open { if let sc = scissor(r, in: t, pad: pad) { enc.setScissorRect(sc); draw() } }
            enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: t.width, height: t.height))
        }
        /// Keeps what follows to the box round all the parts that show.
        func bound(_ enc: MTLRenderCommandEncoder, in t: MTLTexture) {
            guard let open, let first = open.first else { return }
            var x0 = first.x, y0 = first.y, x1 = first.x + first.width, y1 = first.y + first.height
            for r in open { x0 = min(x0, r.x); y0 = min(y0, r.y); x1 = max(x1, r.x + r.width); y1 = max(y1, r.y + r.height) }
            if let sc = scissor(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), in: t, pad: 0) { enc.setScissorRect(sc) }
        }
        if !skip.contains("c"), fresh, let enc = cmd.makeRenderCommandEncoder(descriptor: target(common.causticRaw)), let p = sb["caustic"] {
            var cu = u
            cu.heightPx = Float(Seabed.causticSize)
            enc.setRenderPipelineState(p)
            enc.setVertexBytes(&cu, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setVertexBytes(&sceneData, length: sceneBytes, index: 1)
            enc.setFragmentBytes(&cu, length: MemoryLayout<Uniforms>.stride, index: 0)
            if let squares = Seabed.causticIndex {
                enc.drawIndexedPrimitives(type: .triangle, indexCount: Seabed.causticVertices, indexType: .uint32, indexBuffer: squares, indexBufferOffset: 0)
            }
            enc.endEncoding()
        }
        if !skip.contains("c"), fresh, let enc = cmd.makeRenderCommandEncoder(descriptor: target(common.caustic)), let p = sb["causticSplit"] {
            enc.setRenderPipelineState(p)             // its three colours, each a little apart
            enc.setFragmentTexture(common.causticRaw, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        if !skip.contains("s"), let p = sb["shafts"], let soft = sb["shaftSoft"] {
            if let enc = cmd.makeRenderCommandEncoder(descriptor: target(bed.shaftsRaw)) {
                enc.setRenderPipelineState(p)
                enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.setFragmentBytes(&sceneData, length: sceneBytes, index: 1)
                each(enc, in: bed.shaftsRaw, pad: 12) { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
                enc.endEncoding()
            }
            if let enc = cmd.makeRenderCommandEncoder(descriptor: target(bed.shafts)) {
                enc.setRenderPipelineState(soft)
                enc.setFragmentTexture(bed.shaftsRaw, index: 0)
                each(enc, in: bed.shafts, pad: 4) { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
                enc.endEncoding()
            }
        }
        if sceneData[14].y > 0.01, fresh, let p = sb["breakers"], let enc = cmd.makeRenderCommandEncoder(descriptor: target(common.breakers)) {
            enc.setRenderPipelineState(p)             // where a storm's rollers are breaking, and how deep
            enc.setFragmentTexture(Seabed.noise, index: 7)
            enc.setFragmentBytes(&sceneData, length: sceneBytes, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        if !skip.contains("f"), sceneData[14].y > 0.01, let p = sb["foam"], let soft = sb["foamSoft"] {
            if let enc = cmd.makeRenderCommandEncoder(descriptor: target(bed.foamRaw)) {      // the foam under them
                enc.setRenderPipelineState(p)
                enc.setFragmentTexture(Seabed.noise, index: 7)
                enc.setFragmentTexture(common.breakers, index: 11)
                enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.setFragmentBytes(&sceneData, length: sceneBytes, index: 1)
                each(enc, in: bed.foamRaw, pad: 16) { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
                enc.endEncoding()
            }
            if let enc = cmd.makeRenderCommandEncoder(descriptor: target(bed.foam)) {
                enc.setRenderPipelineState(soft)
                enc.setFragmentTexture(bed.foamRaw, index: 0)
                each(enc, in: bed.foam, pad: 6) { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
                enc.endEncoding()
            }
        }
        var ringsDrawn = false
        // the rain: the rings on the surface and the bubbles under it, as they are this moment (once for all screens)
        if sceneData[13].x > 0.001, fresh, let rings = Seabed.rings, let plumes = Seabed.plumes,
           let p = sb["rings"], let pp = sb["plumes"] {
            if let enc = cmd.makeRenderCommandEncoder(descriptor: target(rings)) {
                enc.setRenderPipelineState(p)
                enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.setFragmentBytes(&sceneData, length: sceneBytes, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            ringsDrawn = true
            let lp = MTLRenderPassDescriptor()
            for i in 0..<8 {
                lp.colorAttachments[i].texture = plumes
                lp.colorAttachments[i].slice = i
                lp.colorAttachments[i].loadAction = .dontCare
                lp.colorAttachments[i].storeAction = .store
            }
            if let enc = cmd.makeRenderCommandEncoder(descriptor: lp) {
                enc.setRenderPipelineState(pp)
                enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.setFragmentBytes(&sceneData, length: sceneBytes, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            Seabed.rainAt = u.time
        }
        // the rocks' shadows, once for each scene
        let rocks = Seabed.rocks.isEmpty ? [] : seabedRockData
        let eye = SIMD3<Float>(0, sceneData[9].w, 0)
        /// How large a thing looks: its size over its distance.
        /// Whether a thing can be in the picture at all: not if it lies wholly to one side of what the eye takes in.
        let reach = Float(size.width / size.height) * 0.40 * min(max(1.9 / Float(size.width / size.height), 0.6), 1.0)
        func inView(_ place: SIMD4<Float>) -> Bool { abs(place.x) - 2.2 * place.w <= max(place.z + 2.2 * place.w, 0) * reach }
        func looks(_ place: SIMD4<Float>) -> Float { place.w / max(simd_length(SIMD3(place.x, place.y, place.z) - eye), 0.1) }
        /// Rocks that look large get the full mesh; the others, and all of them in the shadow picture, the light one.
        func draw(_ enc: MTLRenderCommandEncoder, shadow: Bool = false, depthOnly: Bool = false) {
            for var r in rocks where r.model < Seabed.rocks.count && (shadow || inView(r.data[0])) {
                let rock = Seabed.rocks[r.model]
                let m = !shadow && looks(r.data[0]) > 0.05 ? rock.near : rock.far
                enc.setVertexBuffer(m.vertices, offset: 0, index: 2)
                enc.setVertexBytes(&r.data, length: 4 * MemoryLayout<SIMD4<Float>>.stride, index: 3)
                if !shadow, !depthOnly {
                    enc.setFragmentTexture(rock.colour, index: 0)
                    enc.setFragmentTexture(rock.normal, index: 1)
                }
                enc.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32, indexBuffer: m.indices, indexBufferOffset: 0)
            }
        }
        let corals = Seabed.corals.count < SeabedScene.coralHeights.count ? [] : seabedCoralData
        let lodLog = Renderer.lodLog
        var lodCount = [0, 0, 0, 0], lodTris = [0, 0, 0, 0]
        defer { if lodLog { print("lod corals and plants", lodCount, "triangles", lodTris) } }
        /// Corals have three meshes: full for those that look large, lighter for the middle distance, a few hundred
        /// triangles for the far ones and for the shadow picture.
        /// `soft`: only the soft animals, or only the stony corals; nil for both (the shadow picture, where they stand still).
        func drawCorals(_ enc: MTLRenderCommandEncoder, shadow: Bool = false, soft: Bool? = nil) {
            for var c in corals where (soft == nil || (c.model >= SeabedScene.softFrom) == soft) && (shadow || inView(c.data[0])) {
                let coral = Seabed.corals[c.model]
                let size = looks(c.data[0])
                // a soft animal's tentacles show their corners sooner than a scan's bumps do
                let soft = c.model >= SeabedScene.softFrom
                let m = shadow ? coral.tiny : (size > (soft ? 0.06 : 0.085) ? coral.near : (size > (soft ? 0.030 : 0.040) ? coral.far : (size > 0.018 ? coral.tiny : coral.speck)))
                if lodLog, !shadow { let k = size > (soft ? 0.06 : 0.085) ? 0 : (size > (soft ? 0.030 : 0.040) ? 1 : (size > 0.018 ? 2 : 3)); lodCount[k] += 1; lodTris[k] += m.count / 3 }
                enc.setVertexBuffer(m.vertices, offset: 0, index: 2)
                enc.setVertexBytes(&c.data, length: 4 * MemoryLayout<SIMD4<Float>>.stride, index: 3)
                if !shadow, let colour = coral.colour, let normal = coral.normal {
                    enc.setFragmentTexture(colour, index: 0)
                    enc.setFragmentTexture(normal, index: 1)
                }
                enc.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32, indexBuffer: m.indices, indexBufferOffset: 0)
            }
        }
        let plants = Seabed.plants.count < SeabedScene.plantHeights.count ? [] : seabedPlantData
        /// The plants, by how large each looks; in the shadow picture all of them lightly, standing still.
        func drawPlants(_ enc: MTLRenderCommandEncoder, shadow: Bool = false) {
            for var c in plants where shadow || inView(c.data[0]) {
                let plant = Seabed.plants[c.model]
                let size = looks(c.data[0]) * (c.model == 7 ? 0.7 : 1)       // a kelp is tall for its blades' size
                let k = shadow ? 2 : (size > 0.07 ? 0 : (size > 0.035 ? 1 : (size > 0.016 ? 2 : 3)))
                let m = [plant.near, plant.far, plant.tiny, plant.speck][k]
                if lodLog, !shadow { lodCount[k] += 1; lodTris[k] += m.count / 3 }
                enc.setVertexBuffer(m.vertices, offset: 0, index: 2)
                enc.setVertexBytes(&c.data, length: 4 * MemoryLayout<SIMD4<Float>>.stride, index: 3)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32, indexBuffer: m.indices, indexBufferOffset: 0)
            }
        }
        if let shadows = Seabed.shadows, Seabed.shadowsOf.map({ $0.sun != sceneData[8] || $0.version != seabedVersion }) ?? true, let p = sb["shadow"] {
            let sp = MTLRenderPassDescriptor()
            sp.depthAttachment.texture = shadows
            sp.depthAttachment.loadAction = .clear
            sp.depthAttachment.clearDepth = 1
            sp.depthAttachment.storeAction = .store
            if let enc = cmd.makeRenderCommandEncoder(descriptor: sp) {
                enc.setRenderPipelineState(p)
                enc.setDepthStencilState(depthTested)
                enc.setVertexBytes(&sceneData, length: sceneBytes, index: 1)
                draw(enc, shadow: true)
                drawCorals(enc, shadow: true)
                drawPlants(enc, shadow: true)
                enc.endEncoding()
                Seabed.shadowsOf = (sceneData[8], seabedVersion)
                for (_, other) in seabeds { other.keptOf = nil }        // every screen's kept scenery was lit through the old one
            }
        }
        // The sand, the rocks and the stony corals: drawn only when the light, the water or they themselves have changed,
        // and kept (see sbKeep). All a frame does with them after that is lay the moving light over the kept pictures.
        // (the sky's light as without lightning: a stroke is added to the kept pictures as they are laid on)
        let keptLight = Array(sceneData[0..<10]) + [SIMD4(sceneData[11].x, sceneData[11].y, sceneData[11].z, sceneData[14].z), SIMD4(sceneData[12].x, 0, 0, 0)]
        if bed.keptOf.map({ $0.light != keptLight || $0.version != seabedVersion }) ?? true, let terrain = sb["terrain"] {
            let kp = MTLRenderPassDescriptor()
            for (i, t) in [bed.direct, bed.ambient].enumerated() {
                kp.colorAttachments[i].texture = t
                kp.colorAttachments[i].loadAction = .clear
                kp.colorAttachments[i].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                kp.colorAttachments[i].storeAction = .store
            }
            kp.depthAttachment.texture = bed.depth
            kp.depthAttachment.loadAction = .clear
            kp.depthAttachment.clearDepth = 1
            kp.depthAttachment.storeAction = .store
            if let enc = cmd.makeRenderCommandEncoder(descriptor: kp) {
                var calm = sceneData
                calm[11].w = sceneData[14].z
                calm[14].w = 0
                calm[16].x = 1
                enc.setFragmentTexture(Seabed.shadows, index: 4)
                enc.setFragmentTexture(sandNormal, index: 5)
                enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.setVertexBytes(&calm, length: sceneBytes, index: 1)
                enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.setFragmentBytes(&calm, length: sceneBytes, index: 1)
                enc.setDepthStencilState(depthTested)
                // the rocks' depth first, then corals, rocks and the sand: whatever is hidden is not shaded
                if !rocks.isEmpty, let p = sb["rockDepth"] {
                    enc.setRenderPipelineState(p)
                    draw(enc, depthOnly: true)
                }
                if !corals.isEmpty, let p = sb["coral"] {
                    enc.setRenderPipelineState(p)
                    drawCorals(enc, soft: false)
                }
                if !rocks.isEmpty, let p = sb["rock"] {
                    enc.setRenderPipelineState(p)
                    enc.setDepthStencilState(depthSame)
                    draw(enc)
                    enc.setDepthStencilState(depthTested)
                }
                enc.setRenderPipelineState(terrain)
                enc.setFragmentTexture(sand, index: 0)
                enc.setFragmentTexture(sandNormal, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Seabed.terrainVertices)
                enc.endEncoding()
                bed.keptOf = (keptLight, seabedVersion)
            }
        }
        // The things that move are sorted once into lists of those that share a mesh; a list is drawn at one go.
        if bed.batches?.version != seabedVersion {
            let standing = Seabed.hulls(of: seabedScene, corals: corals), hearts = Seabed.hearts(of: plants)
            func sorted(_ things: [(model: Int, data: [SIMD4<Float>])], hulls: Bool = false, among others: [Seabed.Hull] = [], _ mesh: (Int, Float) -> Seabed.Mesh) -> [Seabed.Batch] {
                var lists: [ObjectIdentifier: (mesh: Seabed.Mesh, places: [SIMD4<Float>], hulls: [SIMD4<Float>])] = [:]
                for t in things where inView(t.data[0]) {
                    let m = mesh(t.model, looks(t.data[0]))
                    lists[ObjectIdentifier(m.vertices), default: (m, [], [])].places += t.data[0..<4]
                    if hulls { lists[ObjectIdentifier(m.vertices)]?.hulls += Seabed.hulls(for: t.data, among: standing, plants: others) }
                }
                func buffer(_ a: [SIMD4<Float>]) -> MTLBuffer? {
                    a.isEmpty ? nil : a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
                }
                return lists.values.compactMap { l in
                    buffer(l.places).map { Seabed.Batch(mesh: l.mesh, places: $0, count: l.places.count / 4, hulls: buffer(l.hulls)) }
                }
            }
            bed.batches = (seabedVersion,
                           sorted(corals.filter { $0.model >= SeabedScene.softFrom }, hulls: true) { model, size in
                               let coral = Seabed.corals[model]
                               return size > 0.06 ? coral.near : (size > 0.030 ? coral.far : (size > 0.018 ? coral.tiny : coral.speck))
                           },
                           sorted(plants, hulls: true, among: hearts) { model, size in
                               let plant = Seabed.plants[model], size = size * (model == 7 ? 0.7 : 1)
                               return size > 0.07 ? plant.near : (size > 0.035 ? plant.far : (size > 0.016 ? plant.tiny : plant.speck))
                           })
        }
        func draw(_ list: [Seabed.Batch], _ enc: MTLRenderCommandEncoder) {
            for b in list {
                enc.setVertexBuffer(b.mesh.vertices, offset: 0, index: 2)
                enc.setVertexBuffer(b.places, offset: 0, index: 3)
                if let h = b.hulls { enc.setVertexBuffer(h, offset: 0, index: 4) }
                enc.drawIndexedPrimitives(type: .triangle, indexCount: b.mesh.count, indexType: .uint32, indexBuffer: b.mesh.indices, indexBufferOffset: 0, instanceCount: b.count)
            }
        }
        // The frame: the kept scenery under this moment's light, the things that move in front of it, and the water
        // behind it all, drawn against the kept depth.
        // (a copy of it: what a pass leaves in a depth picture it was told not to keep is anyone's guess, and plants
        // left in the kept one would show as black ghosts)
        if let b = cmd.makeBlitCommandEncoder() {
            if fresh { b.generateMipmaps(for: common.caustic) }
            if ringsDrawn, let rings = Seabed.rings { b.generateMipmaps(for: rings) }
            b.copy(from: bed.depth, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                   sourceSize: MTLSize(width: bed.depth.width, height: bed.depth.height, depth: 1),
                   to: bed.depthNow, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            b.endEncoding()
        }
        pass.depthAttachment.texture = bed.depthNow
        pass.depthAttachment.loadAction = .load
        pass.depthAttachment.storeAction = .dontCare
        // (each drawn by the shader built for this weather)
        let foamy = sceneData[14].y > 0.01 ? 4 : 0
        let weather = (sceneData[13].y > 1.016 ? 1 : 0) | (sceneData[13].x > 0.001 ? 2 : 0) | foamy | (sceneData[13].y >= 1.4 ? 8 : 0)
        // The fish, moved on to this moment; and their shadows.
        var shoal: (list: MTLBuffer, runs: [(model: Int, from: Int, count: Int)])?
        if !skip.contains("i"), seabedFish > 0 || seabedCrabs > 0 || seabedHorses > 0, Seabed.fishModels.count == SeabedShoal.horseModel + SeabedShoal.horseModels {
            SeabedShoal.shared.horses.sway = sceneData[13].y          // (the kelp they hold sways as the weather has it)
            let (places, runs) = SeabedShoal.shared.update(time: time, scene: seabedScene, version: seabedVersion, count: seabedFish)
            let bytes = places.count * MemoryLayout<SIMD4<Float>>.stride
            // (three lists in turn: the one the last frame was drawn from may still be in use)
            bed.shoalTurn = (bed.shoalTurn + 1) % 3
            while bed.shoal.count < 3 { if let b = device.makeBuffer(length: max(bytes, 64), options: .storageModeShared) { bed.shoal.append(b) } else { break } }
            if bed.shoal.count == 3, bytes > 0 {
                if bed.shoal[bed.shoalTurn].length < bytes, let b = device.makeBuffer(length: bytes, options: .storageModeShared) { bed.shoal[bed.shoalTurn] = b }
                let list = bed.shoal[bed.shoalTurn]
                if list.length >= bytes {
                    places.withUnsafeBytes { list.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                    shoal = (list, runs)
                }
            }
        }
        // (the kelp gives way before the sea horses: the plants' shader is told where they are)
        if seabedHorses > 0, shoal != nil {
            for (n, h) in SeabedShoal.shared.horses.parted.prefix(SeabedHorses.partings).enumerated() { sceneData[sceneData.count - SeabedHorses.partings + n] = h }
        }
        // (with no fish the picture is cleared once, and then left alone)
        let shaded = !skip.contains("h") && shoal != nil
        if fresh, let shadows = Seabed.shoalShadows, let p = sb["shoalShadow"], shaded || Seabed.shoalShaded {
            Seabed.shoalShaded = shaded
            let sp = shoalPass ?? MTLRenderPassDescriptor()
            shoalPass = sp
            sp.depthAttachment.texture = shadows
            sp.depthAttachment.loadAction = .clear
            sp.depthAttachment.clearDepth = 1
            sp.depthAttachment.storeAction = .store
            if let enc = cmd.makeRenderCommandEncoder(descriptor: sp) {
                if !skip.contains("h"), let shoal {
                    enc.setRenderPipelineState(p)
                    enc.setDepthStencilState(depthTested)
                    enc.setVertexBytes(&sceneData, length: sceneBytes, index: 1)
                    for run in shoal.runs {
                        let mesh = Seabed.fishModels[run.model == 1 ? 0 : run.model]        // (a tetra's shadow: the plain model's)
                        enc.setVertexBuffer(mesh.vertices, offset: 0, index: 2)
                        enc.setVertexBuffer(shoal.list, offset: run.from * 4 * MemoryLayout<SIMD4<Float>>.stride, index: 3)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.count, indexType: .uint32, indexBuffer: mesh.indices, indexBufferOffset: 0, instanceCount: run.count)
                    }
                }
                enc.endEncoding()
            }
        }
        // The picture is drawn aside, and laid on the screen with its edges smoothed (sbSmooth).
        var screen: MTLTexture?
        if !skip.contains("m"), sb["smooth"] != nil, let to = pass.colorAttachments[0].texture {
            if bed.frame == nil || bed.frame!.width != to.width || bed.frame!.height != to.height || bed.frame!.pixelFormat != to.pixelFormat {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: to.pixelFormat, width: to.width, height: to.height, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                bed.frame = device.makeTexture(descriptor: d)
                bed.frameWhole = false
            }
            if let frame = bed.frame { screen = to; pass.colorAttachments[0].texture = frame }
        }
        let canvas = pass.colorAttachments[0].texture
        if open != nil { pass.colorAttachments[0].loadAction = .load }       // (what is under the windows stays as it was)
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass), let sky = sb["sky\(weather)"], let scenery = sb["scenery\(foamy)"] else { return }
        enc.setFragmentTexture(bed.direct, index: 0)
        enc.setFragmentTexture(bed.ambient, index: 1)
        enc.setFragmentTexture(common.caustic, index: 2)
        enc.setFragmentTexture(bed.shafts, index: 3)
        enc.setFragmentTexture(bed.foam, index: 6)
        enc.setFragmentTexture(Seabed.shadows, index: 4)
        enc.setFragmentTexture(common.breakers, index: 11)
        enc.setFragmentTexture(Seabed.rings, index: 8)
        enc.setFragmentTexture(Seabed.plumes, index: 9)
        enc.setVertexTexture(Seabed.shapes, index: 5)
        enc.setFragmentTexture(Seabed.shoalShadows, index: 12)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setVertexBytes(&sceneData, length: sceneBytes, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setFragmentBytes(&sceneData, length: sceneBytes, index: 1)
        if let hide = parts?.hide, let canvas, let cover = sb["cover"] {
            enc.setRenderPipelineState(cover)
            enc.setDepthStencilState(depthCover)
            for r in hide { if let sc = scissor(r, in: canvas, pad: 0) { enc.setScissorRect(sc); enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) } }
            enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        }
        if !skip.contains("g") {
            enc.setRenderPipelineState(scenery)
            enc.setDepthStencilState(depthBehind)
            if let canvas { each(enc, in: canvas) { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) } }
        }
        enc.setDepthStencilState(depthTested)
        if let canvas { bound(enc, in: canvas) }
        if !skip.contains("a"), let list = bed.batches?.soft, !list.isEmpty, let p = sb["soft\(foamy)"] {
            enc.setRenderPipelineState(p)
            draw(list, enc)
        }
        if !skip.contains("p"), let list = bed.batches?.plants, !list.isEmpty, let p = sb["plant\(foamy)"] {
            enc.setRenderPipelineState(p)
            draw(list, enc)
        }
        if !skip.contains("k") {
            enc.setRenderPipelineState(sky)
            enc.setDepthStencilState(depthSame)
            if let canvas { each(enc, in: canvas) { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }; bound(enc, in: canvas) }
        }
        // The fish last, the farthest first: their fins are clear, and show what is behind them.
        // The far ones from the plain model; the last of the list, close to the eye, from the finer one.
        // Each run of them from its own model: the tetras far off from the plain one, those close to the eye from the
        // finer one, each reef fish from its kind's.
        if !skip.contains("i"), let shoal, let p = sb["fish\(foamy)"] {
            enc.setRenderPipelineState(p)
            enc.setDepthStencilState(depthTested)
            for run in shoal.runs {
                let mesh = Seabed.fishModels[run.model]
                enc.setVertexBuffer(mesh.vertices, offset: 0, index: 2)
                enc.setVertexBuffer(shoal.list, offset: run.from * 4 * MemoryLayout<SIMD4<Float>>.stride, index: 3)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.count, indexType: .uint32, indexBuffer: mesh.indices, indexBufferOffset: 0, instanceCount: run.count)
            }
        }
        enc.endEncoding()
        pass.depthAttachment.texture = nil
        // The picture's edges smoothed, onto the screen.
        if let screen, let frame = bed.frame, let p = sb["smooth"] {
            pass.colorAttachments[0].texture = screen
            pass.colorAttachments[0].loadAction = .dontCare
            if let enc = cmd.makeRenderCommandEncoder(descriptor: pass) {
                enc.setFragmentTexture(frame, index: 0)
                if open != nil, let copy = sb["copy"] {       // under the windows the picture as it is; smoothed where it shows
                    enc.setRenderPipelineState(copy)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
                enc.setRenderPipelineState(p)
                each(enc, in: screen) { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
                enc.endEncoding()
            }
            if open == nil { bed.frameWhole = true }
        }
    }

    /// Draws the reef aquarium: paints the still layers the first time, then lays them on the
    /// screen with the moving things between them.
    func encodeAquarium(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor, size: CGSize, time: Double) {
        let key = "\(Int(size.width))x\(Int(size.height))"
        if tanks[key] == nil {
            tanks[key] = Aquarium(device: device, width: Int(size.width), height: Int(size.height), format: layerFormat, causticFormat: hazeFormat)
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = Scene.aquarium.clear
        guard let tank = tanks[key] else { cmd.makeRenderCommandEncoder(descriptor: pass)?.endEncoding(); return }
        var u = Uniforms(time: Float(time.truncatingRemainder(dividingBy: 14_400) + 400), aspect: Float(size.width / size.height),
                         heightPx: Float(size.height), count: UInt32(Aquarium.stones))
        func target(_ t: MTLTexture) -> MTLRenderPassDescriptor {
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = t
            p.colorAttachments[0].loadAction = .clear
            p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            p.colorAttachments[0].storeAction = .store
            return p
        }
        func quads(_ enc: MTLRenderCommandEncoder, _ name: String, _ n: Int, from: Int = 0, _ uniforms: inout Uniforms) {
            guard let p = aq[name] else { return }
            enc.setRenderPipelineState(p)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n, baseInstance: from)
        }
        func full(_ enc: MTLRenderCommandEncoder, _ name: String, _ uniforms: inout Uniforms) {
            guard let p = aq[name] else { return }
            enc.setRenderPipelineState(p)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if !tank.painted {
            let far = Aquarium.stones - Aquarium.frontStones
            if let enc = cmd.makeRenderCommandEncoder(descriptor: target(tank.back)) {
                full(enc, "backdrop", &u)
                quads(enc, "pebble", far, &u)
                enc.endEncoding()
            }
            if let enc = cmd.makeRenderCommandEncoder(descriptor: target(tank.front)) {
                quads(enc, "pebble", Aquarium.frontStones, from: far, &u)
                enc.endEncoding()
            }
            tank.painted = true
        }
        if let enc = cmd.makeRenderCommandEncoder(descriptor: target(tank.caustic)) {
            full(enc, "caustic", &u)
            enc.endEncoding()
        }
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        var layer = u
        layer.count = 0
        enc.setFragmentTexture(tank.back, index: 0)
        enc.setFragmentTexture(tank.caustic, index: 1)
        full(enc, "composite", &layer)
        quads(enc, "petal", Aquarium.flowers * 110, &u)
        quads(enc, "fish", Aquarium.fish, &u)
        quads(enc, "bubble", Aquarium.bubbles, &u)
        layer.count = 1
        enc.setFragmentTexture(tank.front, index: 0)
        full(enc, "composite", &layer)
        enc.endEncoding()
    }

    /// Steps the Lenia world for this screen size up to `time` and draws it.
    func encodeLenia(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor, size: CGSize, time: Double) {
        let key = "\(Int(size.width))x\(Int(size.height))"
        if lenias[key] == nil { lenias[key] = Lenia(device: device, aspect: Double(size.width / size.height), species: leniaSpecies[leniaType]) }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = Scene.lenia.clear
        guard let world = lenias[key] else { cmd.makeRenderCommandEncoder(descriptor: pass)?.endEncoding(); return }

        let step = Int((time * world.rate).rounded(.down))
        var need = 0
        if let done = world.done {
            need = step - done
            if need < 0 || need > 4 { need = 1 }          // after a pause: carry on from here, don't catch up
        } else {
            need = Int(ProcessInfo.processInfo.environment["FLOW_LENIA_WARM"] ?? "") ?? 0
        }
        world.done = step
        var sim = LeniaSim(inv: SIMD2(1 / Float(world.w), 1 / Float(world.h)), taps: UInt32(world.taps),
                           dt: 1 / world.species.T, mu: world.species.mu, sigma: world.species.sigma, gn: UInt32(world.species.gn))
        var culls = world.cullDiscs(at: time)
        for _ in 0..<need {
            let sp = MTLRenderPassDescriptor()
            sp.colorAttachments[0].texture = world.tex[1 - world.cur]
            sp.colorAttachments[0].loadAction = .dontCare
            sp.colorAttachments[0].storeAction = .store
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: sp) else { break }
            enc.setRenderPipelineState(leniaStep)
            enc.setFragmentTexture(world.tex[world.cur], index: 0)
            enc.setFragmentBytes(&sim, length: MemoryLayout<LeniaSim>.stride, index: 0)
            enc.setFragmentBuffer(world.kernel, offset: 0, index: 1)
            enc.setFragmentBytes(&culls, length: 8 * MemoryLayout<SIMD4<Float>>.stride, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            world.cur = 1 - world.cur
        }
        if time - world.lastCheck > 1 || time < world.lastCheck {
            world.lastCheck = time
            let newest = world.tex[world.cur]
            cmd.addCompletedHandler { _ in world.census(of: newest, time: time) }
        }

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        var view = LeniaView(size: SIMD2(Float(world.w), Float(world.h)), frac: Float(time * world.rate - Double(step)), mu: world.species.mu)
        enc.setRenderPipelineState(leniaView)
        enc.setFragmentTexture(world.tex[1 - world.cur], index: 0)
        enc.setFragmentTexture(world.tex[world.cur], index: 1)
        enc.setFragmentBytes(&view, length: MemoryLayout<LeniaView>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    func bench(width: Int, height: Int, scene: Scene) -> Double {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        td.usage = [.renderTarget]
        td.storageMode = .private
        let tex = device.makeTexture(descriptor: td)!
        var times: [Double] = []
        var cpu0 = 0.0
        let frames = Int(ProcessInfo.processInfo.environment["FLOW_BENCH_FRAMES"] ?? "") ?? 300       // (more, to look at where the time goes)
        for i in 0..<(frames + 10) {
            if i == 10 {
                open = Renderer.testCover.map { Renderer.parts(width: width, height: height, covers: $0) }
                var ru0 = rusage(); getrusage(RUSAGE_SELF, &ru0)
                cpu0 = Double(ru0.ru_utime.tv_sec + ru0.ru_stime.tv_sec) + Double(ru0.ru_utime.tv_usec + ru0.ru_stime.tv_usec) / 1e6
            }
            let cmd = queue.makeCommandBuffer()!
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = tex
            pass.colorAttachments[0].storeAction = .store
            encode(cmd, pass: pass, size: CGSize(width: width, height: height), time: 50 + Double(i) / 20, scene: scene)
            cmd.commit()
            cmd.waitUntilCompleted()
            if i >= 10 { times.append(cmd.gpuEndTime - cmd.gpuStartTime) }
        }
        times.sort()
        var ru = rusage(); getrusage(RUSAGE_SELF, &ru)
        let cpu = Double(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) + Double(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6
        print(String(format: "cpu %.3f ms a frame", (cpu - cpu0) / Double(frames) * 1000))
        return times[times.count / 4] * 1000      // the lower quartile: other work on the GPU only ever adds
    }

    /// For trying the drawing of a partly covered screen: FLOW_COVER="x,y,w,h;x,y,w,h" (pixels), the windows over it.
    static let testCover: [MTLScissorRect]? = ProcessInfo.processInfo.environment["FLOW_COVER"].map {
        $0.split(separator: ";").compactMap { r in
            let v = r.split(separator: ",").compactMap { Int($0) }
            return v.count == 4 ? MTLScissorRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
        }
    }

    /// Renders one frame offscreen and writes it as a PNG.
    func snapshot(width: Int, height: Int, time: Double, scene: Scene = scene, to url: URL) throws {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: td), let cmd = queue.makeCommandBuffer() else { throw NSError(domain: "flow", code: 2) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].storeAction = .store
        if let covers = Renderer.testCover, let before = queue.makeCommandBuffer() {       // (the whole picture as it was two seconds before, then the parts)
            encode(before, pass: pass, size: CGSize(width: width, height: height), time: time - 2, scene: scene)
            before.commit()
            open = Renderer.parts(width: width, height: height, covers: covers)
        }
        encode(cmd, pass: pass, size: CGSize(width: width, height: height), time: time, scene: scene)
        cmd.commit()
        cmd.waitUntilCompleted()
        if ProcessInfo.processInfo.environment["FLOW_GPU"] != nil { print(String(format: "gpu %.2f ms", (cmd.gpuEndTime - cmd.gpuStartTime) * 1000)) }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        tex.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: info),
              let img = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw NSError(domain: "flow", code: 3) }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }
}
