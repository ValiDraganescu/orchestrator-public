import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Draws one frame of a scene with Core Image. All geometry is in canvas
/// pixels; the result is scaled to the render size at the end. Pictures and
/// text are made once and kept (one painter per scene).
public final class VideoPainter: @unchecked Sendable {
    public let scene: VideoScene
    private let lock = NSLock()
    private var pictures: [String: CIImage] = [:]
    private var texts: [Int: (scale: CGFloat, image: CIImage, margin: CGFloat)] = [:]
    private var cubes: [VideoColor: Data] = [:]

    public init(scene: VideoScene) { self.scene = scene }

    private var W: CGFloat { scene.canvas.width }
    private var H: CGFloat { scene.canvas.height }

    /// A canvas rect (top-left origin) in Core Image's coordinates (bottom-left).
    private func ci(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }

    /// The frame at `t`. `frames` are the composition's source frames by track.
    public func render(at t: Double, frames: [Int32: CIImage], scale: CGFloat) -> CIImage {
        let canvas = CGRect(origin: .zero, size: scene.canvas)
        var out = CIImage(color: CIColor(cgColor: scene.background.cgColor)).cropped(to: canvas)

        // The main picture, two clips at once in a transition.
        let mains = scene.mains.filter { $0.contains(t) }
        var mods = Array(repeating: Mod(), count: mains.count)
        if mains.count >= 2, let incoming = mains.last, let kind = incoming.transition, incoming.overlap > 0,
           VideoKernels.functions[kind] != nil {
            // A ported transition: both clips drawn whole over the background, mixed by its kernel.
            let p = min(1, max(0, (t - incoming.at) / incoming.overlap))
            let o = mains.count - 2
            for item in mains.prefix(o) { out = draw(item, at: t, frames: frames, scale: scale, mod: Mod(), over: out) }
            let from = draw(mains[o], at: t, frames: frames, scale: scale, mod: Mod(), over: out)
            let to = draw(incoming, at: t, frames: frames, scale: scale, mod: Mod(), over: out)
            out = VideoKernels.transition(kind, from: from, to: to, progress: p, canvas: canvas)
                ?? from.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": to, "inputTime": p])
            return finish(out, at: t, frames: frames, scale: scale)
        }
        if mains.count >= 2, let incoming = mains.last, let kind = incoming.transition, incoming.overlap > 0 {
            let p = min(1, max(0, (t - incoming.at) / incoming.overlap)), e = ease(p)
            let o = mains.count - 2, n = mains.count - 1
            switch kind {
            case "dip":
                mods[o].opacity = max(0, 1 - 2 * p); mods[n].opacity = max(0, 2 * p - 1)
            case "zoom":
                mods[n].scale = 1.15 - 0.15 * e; mods[n].opacity = e
            case "blur":
                let r = sin(Double.pi * p) * Double(H) * 0.02
                mods[o].blur = r; mods[n].blur = r; mods[n].opacity = e
            case let k where k.hasPrefix("slide-") || k.hasPrefix("push-"):
                let d = direction(k)
                mods[n].dx = -d.x * (1 - e) * Double(W); mods[n].dy = -d.y * (1 - e) * Double(H)
                if k.hasPrefix("push-") { mods[o].dx = d.x * e * Double(W); mods[o].dy = d.y * e * Double(H) }
            case let k where k.hasPrefix("wipe-"):
                mods[n].wipe = (direction(k), e)
            default:
                mods[n].opacity = e
            }
        }
        for (i, item) in mains.enumerated() {
            out = draw(item, at: t, frames: frames, scale: scale, mod: mods[i], over: out)
        }
        return finish(out, at: t, frames: frames, scale: scale)
    }

    /// The layers over the main picture, then the frame at the render size.
    private func finish(_ main: CIImage, at t: Double, frames: [Int32: CIImage], scale: CGFloat) -> CIImage {
        var out = main
        for item in scene.layers where item.contains(t) {
            if case .sound = item.content { continue }
            out = draw(item, at: t, frames: frames, scale: scale, mod: Mod(), over: out)
        }
        return out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .cropped(to: CGRect(x: 0, y: 0, width: (W * scale).rounded(), height: (H * scale).rounded()))
    }

    // MARK: What is where (for pointing at things in the picture)

    /// Where `item` is on the canvas at `t` (top-left origin), from its frame
    /// and keys, and for text from its drawn box. Entrances and exits are
    /// left out: it is where the item sits. Nil for sound.
    public func outline(of item: VideoScene.Item, at t: Double) -> CGRect? {
        if case .sound = item.content { return nil }
        let local = t - item.origin
        let keyed = keyValues(item.place.keys, at: local)
        var rect = keyed.frame ?? frameRect(item.place.frame) ?? CGRect(origin: .zero, size: scene.canvas)
        if case .text(let spec) = item.content, !spec.isTicker, let made = text(spec, index: item.index, scale: 1) {
            let placed = placedText(made.image, margin: made.margin, spec: spec, frame: item.place.frame == nil ? nil : ci(rect))
            rect = canvasRect(placed.extent.insetBy(dx: made.margin, dy: made.margin))
        }
        if let s = keyed.scale, s != 1 {
            rect = CGRect(x: rect.midX - rect.width * s / 2, y: rect.midY - rect.height * s / 2, width: rect.width * s, height: rect.height * s)
        }
        return rect
    }

    /// The items drawn at `point` of the canvas at `t`, the topmost first.
    public func items(at point: CGPoint, time t: Double) -> [VideoScene.Item] {
        scene.visible(at: t).reversed().filter { outline(of: $0, at: t)?.contains(point) ?? false }
    }

    // MARK: One item

    struct Mod {
        var dx = 0.0, dy = 0.0, opacity = 1.0, scale = 1.0, rotate = 0.0, blur = 0.0
        var wipe: (CGPoint, Double)?
    }

    private func draw(_ item: VideoScene.Item, at t: Double, frames: [Int32: CIImage], scale: CGFloat, mod: Mod, over base: CIImage) -> CIImage {
        // Time in the item's own span (a followed layer's pieces share one),
        // and in its recording (`clipTime`).
        let local = t - item.origin, span = item.finish - item.origin
        let clipTime = t - item.at
        let place = item.place
        var mod = mod

        // Where, after keyframes.
        var rect = frameRect(place.frame) ?? CGRect(origin: .zero, size: scene.canvas)
        var keyed = keyValues(place.keys, at: local)
        if let f = keyed.frame { rect = f }
        mod.opacity *= (keyed.opacity ?? place.opacity ?? 1)
        mod.scale *= keyed.scale ?? 1
        mod.rotate += keyed.rotate ?? 0
        keyed.frame = nil

        // How it appears and goes.
        if let enter = place.enter, local < enter.duration {
            apply(enter, progress: local / enter.duration, entering: true, rect: rect, to: &mod)
        }
        if let exit = place.exit, span - local < exit.duration {
            apply(exit, progress: (span - local) / exit.duration, entering: false, rect: rect, to: &mod)
        }
        guard mod.opacity > 0.001 else { return base }

        // What, placed in its rect (in Core Image coordinates from here on).
        var picture: CIImage
        let target = ci(rect)
        switch item.content {
        case .video(let src, let start, let speed):
            guard let frame = frames[item.videoTrack] else { return base }
            let raw = blurred(frame, src: src, at: start + clipTime * speed)
            picture = fitted(effects(cropped(raw, place.crop), place.effects, local: local, length: span), into: target, fit: place.fit ?? (item.isMain ? "fit" : "fill"))
        case .image(let path):
            guard let image = loadPicture(path) else { return base }
            picture = fitted(effects(cropped(image, place.crop), place.effects, local: local, length: span), into: target,
                             fit: place.fit ?? (place.frame == nil ? "fit" : "fill"))
        case .color(let color):
            picture = CIImage(color: CIColor(cgColor: color.cgColor)).cropped(to: target)
        case .text(let spec):
            guard let made = text(spec, index: item.index, scale: scale) else { return base }
            if spec.isTicker {
                picture = ticker(made.image, margin: made.margin, spec: spec, in: target, local: local, speed: item.scroll ?? 160)
            } else {
                picture = placedText(made.image, margin: made.margin, spec: spec, frame: place.frame == nil ? nil : target)
                rect = canvasRect(picture.extent)
            }
            picture = effects(picture, place.effects, local: local, length: span)
        case .sound:
            return base
        }

        // A slow push in on the picture, kept inside its rect.
        if let zoom = place.effects?.first(where: { $0.type == "zoom" }) {
            let from = zoom.from ?? 1, to = zoom.to ?? (zoom.amount ?? 1.12)
            let z = from + (to - from) * min(1, max(0, local / max(0.01, span)))
            picture = picture.transformed(by: about(target, scale: z, rotate: 0)).cropped(to: target)
        }

        let shaped = ci(rect)
        let corner = place.circle == true ? min(shaped.width, shaped.height) / 2 : CGFloat(place.radius ?? 0)
        if corner > 0 { picture = masked(picture, rect: shaped, radius: corner) }
        if let width = place.border, width > 0 {
            let stroke = CIFilter.roundedRectangleStrokeGenerator()
            stroke.extent = shaped.insetBy(dx: CGFloat(width) / 2, dy: CGFloat(width) / 2)
            stroke.radius = Float(max(0, corner - CGFloat(width) / 2))
            stroke.width = Float(width)
            stroke.color = CIColor(cgColor: (VideoColor(place.borderColor) ?? .white).cgColor)
            if let line = stroke.outputImage { picture = line.composited(over: picture) }
        }
        if let size = place.shadow, size > 0 {
            let shape = CIFilter.roundedRectangleGenerator()
            shape.extent = shaped
            shape.radius = Float(corner)
            shape.color = CIColor(red: 0, green: 0, blue: 0, alpha: 0.55)
            // Not clamped: clamping stretches the shape's edge rows out forever,
            // and the blur turns them into bands across the canvas.
            if let shadow = shape.outputImage?.applyingGaussianBlur(sigma: size / 2)
                .cropped(to: shaped.insetBy(dx: -CGFloat(size) * 3, dy: -CGFloat(size) * 3))
                .transformed(by: CGAffineTransform(translationX: 0, y: -CGFloat(size) * 0.35)) {
                picture = picture.composited(over: shadow)
            }
        }

        if let (edge, amount) = mod.wipe { picture = picture.cropped(to: wiped(picture.extent, edge: edge, amount: amount)) }
        if mod.blur > 0.5 {
            let extent = picture.extent
            picture = picture.clampedToExtent().applyingGaussianBlur(sigma: mod.blur).cropped(to: extent)
        }
        if mod.scale != 1 || mod.rotate != 0 { picture = picture.transformed(by: about(shaped, scale: mod.scale, rotate: mod.rotate)) }
        if mod.dx != 0 || mod.dy != 0 { picture = picture.transformed(by: CGAffineTransform(translationX: mod.dx, y: -mod.dy)) }
        if mod.opacity < 0.999 {
            picture = picture.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(mod.opacity))])
        }
        if let mode = place.blend, let mixed = VideoKernels.blend(mode, picture, over: base) { return mixed }
        return picture.composited(over: base)
    }

    // MARK: Geometry

    private func frameRect(_ f: [Double]?) -> CGRect? {
        guard let f, f.count == 4, f[2] > 0, f[3] > 0 else { return nil }
        return CGRect(x: f[0], y: f[1], width: f[2], height: f[3])
    }

    private func canvasRect(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }

    private func about(_ r: CGRect, scale: Double, rotate: Double) -> CGAffineTransform {
        CGAffineTransform(translationX: r.midX, y: r.midY)
            .rotated(by: -rotate * .pi / 180)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -r.midX, y: -r.midY)
    }

    /// `slide-left` → (-1, 0): the way it moves, y down.
    private func direction(_ name: String) -> CGPoint {
        if name.hasSuffix("left") { return CGPoint(x: -1, y: 0) }
        if name.hasSuffix("right") { return CGPoint(x: 1, y: 0) }
        if name.hasSuffix("up") { return CGPoint(x: 0, y: -1) }
        return CGPoint(x: 0, y: 1)
    }

    private func ease(_ p: Double) -> Double { let x = min(1, max(0, p)); return x * x * (3 - 2 * x) }

    private func apply(_ motion: VideoMotion, progress: Double, entering: Bool, rect: CGRect, to mod: inout Mod) {
        let p = min(1, max(0, progress)), e = ease(p)
        switch motion.type {
        case "fade":
            mod.opacity *= e
        case "pop":
            let c = 1.70158, x = p - 1
            mod.scale *= 0.6 + 0.4 * (1 + (c + 1) * x * x * x + c * x * x)
            mod.opacity *= min(1, p * 2)
        case "zoom":
            mod.scale *= 1.25 - 0.25 * e
            mod.opacity *= e
        case let k where k.hasPrefix("slide-"):
            // Entering, it comes in moving that way from beyond the canvas;
            // going, it leaves moving that way.
            let d = direction(k), towards = entering ? CGPoint(x: -d.x, y: -d.y) : d
            let reach = towards.x > 0 ? W - rect.minX : towards.x < 0 ? rect.maxX : towards.y > 0 ? H - rect.minY : rect.maxY
            let away = (1 - e) * Double(reach)
            mod.dx += Double(towards.x) * away
            mod.dy += Double(towards.y) * away
        case let k where k.hasPrefix("wipe-"):
            mod.wipe = (direction(k), e)
        default:
            mod.opacity *= e
        }
    }

    /// The part of `r` shown when a wipe moving `edge` is `amount` done.
    private func wiped(_ r: CGRect, edge: CGPoint, amount: Double) -> CGRect {
        let a = CGFloat(min(1, max(0, amount)))
        if edge.x > 0 { return CGRect(x: r.minX, y: r.minY, width: r.width * a, height: r.height) }
        if edge.x < 0 { return CGRect(x: r.maxX - r.width * a, y: r.minY, width: r.width * a, height: r.height) }
        // y down on the canvas: "down" reveals from the top, which is Core Image's max y.
        if edge.y > 0 { return CGRect(x: r.minX, y: r.maxY - r.height * a, width: r.width, height: r.height * a) }
        return CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height * a)
    }

    private struct Keyed { var frame: CGRect?; var opacity: Double?; var scale: Double?; var rotate: Double? }

    private func keyValues(_ keys: [VideoKey]?, at t: Double) -> Keyed {
        guard let keys, !keys.isEmpty else { return Keyed() }
        let sorted = keys.sorted { $0.t < $1.t }
        func value(_ pick: (VideoKey) -> [Double]?) -> [Double]? {
            let marks = sorted.compactMap { k in pick(k).map { (k.t, $0) } }
            guard let first = marks.first else { return nil }
            if t <= first.0 { return first.1 }
            guard let last = marks.last, t < last.0 else { return marks.last?.1 }
            let i = marks.firstIndex { $0.0 > t }!, a = marks[i - 1], b = marks[i]
            let p = ease((t - a.0) / max(0.0001, b.0 - a.0))
            return zip(a.1, b.1).map { $0 + ($1 - $0) * p }
        }
        var out = Keyed()
        if let f = value({ $0.frame?.count == 4 ? $0.frame : nil }) { out.frame = CGRect(x: f[0], y: f[1], width: f[2], height: f[3]) }
        out.opacity = value { $0.opacity.map { [$0] } }?.first
        out.scale = value { $0.scale.map { [$0] } }?.first
        out.rotate = value { $0.rotate.map { [$0] } }?.first
        return out
    }

    // MARK: Pictures

    private func cropped(_ image: CIImage, _ crop: [Double]?) -> CIImage {
        let e = image.extent
        guard let c = crop, c.count == 4, c[2] > 0, c[3] > 0 else { return image }
        let r = CGRect(x: e.minX + c[0], y: e.maxY - c[1] - c[3], width: c[2], height: c[3]).intersection(e)
        guard !r.isEmpty else { return image }
        return image.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
    }

    private func fitted(_ image: CIImage, into r: CGRect, fit: String) -> CIImage {
        let e = image.extent
        guard e.width > 0, e.height > 0, !e.isInfinite else { return image.cropped(to: r) }
        var sx = r.width / e.width, sy = r.height / e.height
        switch fit {
        case "stretch": break
        case "fit": sx = min(sx, sy); sy = sx
        default: sx = max(sx, sy); sy = sx
        }
        let w = e.width * sx, h = e.height * sy
        let moved = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
            .concatenating(CGAffineTransform(scaleX: sx, y: sy))
            .concatenating(CGAffineTransform(translationX: r.midX - w / 2, y: r.midY - h / 2)))
        return moved.cropped(to: r)
    }

    private func masked(_ image: CIImage, rect: CGRect, radius: CGFloat) -> CIImage {
        let shape = CIFilter.roundedRectangleGenerator()
        shape.extent = rect
        shape.radius = Float(radius)
        shape.color = .white
        guard let mask = shape.outputImage else { return image }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = mask
        return blend.outputImage?.cropped(to: rect) ?? image
    }

    /// The edit's blur boxes on a frame of `src` at its own time `t`.
    private func blurred(_ frame: CIImage, src: String, at t: Double) -> CIImage {
        var image = frame
        let e = frame.extent
        for blur in scene.blurs where blur.src == src && blur.start <= t && t <= blur.end && blur.box.count == 4 {
            let b = blur.box
            // Whole pixels: a box edge on a fraction is see-through there,
            // the blur spreads that, and the text shows.
            let box = CGRect(x: e.minX + b[0], y: e.maxY - b[1] - b[3], width: b[2], height: b[3]).integral.intersection(e.integral)
            guard !box.isEmpty else { continue }
            let soft = image.cropped(to: box).clampedToExtent().applyingGaussianBlur(sigma: blur.strength ?? 40).cropped(to: box)
            image = soft.composited(over: image)
        }
        return image
    }

    private func loadPicture(_ path: String) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        if let hit = pictures[path] { return hit }
        guard let image = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true]) else { return nil }
        let flat = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        pictures[path] = flat
        return flat
    }

    // MARK: Text

    /// The text's picture in canvas pixels, made at the render scale so it stays sharp.
    private func text(_ spec: VideoTextSpec, index: Int, scale: CGFloat) -> (image: CIImage, margin: CGFloat)? {
        lock.lock()
        if let hit = texts[index], hit.scale == scale { lock.unlock(); return (hit.image, hit.margin) }
        lock.unlock()
        guard let made = spec.raster(scale: scale) else { return nil }
        let image = CIImage(cgImage: made.image).transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        lock.lock(); texts[index] = (scale, image, made.margin / scale); lock.unlock()
        return (image, made.margin / scale)
    }

    /// A text box at its look's spot, or inside its frame by its alignment.
    private func placedText(_ image: CIImage, margin: CGFloat, spec: VideoTextSpec, frame: CGRect?) -> CIImage {
        let box = CGSize(width: image.extent.width - 2 * margin, height: image.extent.height - 2 * margin)
        let origin: CGPoint
        if let frame {
            let x = frame.minX + (frame.width - box.width) * CGFloat(spec.align)
            origin = CGPoint(x: x, y: frame.midY - box.height / 2)
        } else {
            let left = spec.spot.x - box.width * spec.anchor.x, top = spec.spot.y - box.height * spec.anchor.y
            origin = CGPoint(x: left, y: H - top - box.height)
        }
        return image.transformed(by: CGAffineTransform(translationX: origin.x - margin, y: origin.y - margin))
            .cropped(to: CGRect(origin: origin, size: box).insetBy(dx: -margin, dy: -margin))
    }

    /// A band with the text moving left through it, again and again.
    private func ticker(_ image: CIImage, margin: CGFloat, spec: VideoTextSpec, in band: CGRect, local: Double, speed: Double) -> CIImage {
        var out = CIImage(color: CIColor(cgColor: (spec.background ?? .black).cgColor)).cropped(to: band)
        let w = image.extent.width - 2 * margin, h = image.extent.height - 2 * margin
        guard w > 1 else { return out }
        let gap = band.height * 2, period = w + gap
        // The first copy comes in at the right edge; the next follow it.
        var x = band.maxX - CGFloat(local * speed)
        if x + w < band.minX { x += ((band.minX - w - x) / period).rounded(.up) * period }
        while x < band.maxX {
            let moved = image.transformed(by: CGAffineTransform(translationX: x - margin, y: band.midY - h / 2 - margin))
            out = moved.composited(over: out)
            x += period
        }
        return out.cropped(to: band)
    }

    // MARK: Effects

    private func effects(_ image: CIImage, _ list: [VideoEffect]?, local: Double, length: Double) -> CIImage {
        guard let list, !list.isEmpty else { return image }
        let extent = image.extent
        var out = image
        for effect in list {
            let a = effect.amount
            switch effect.type {
            case "blur":
                out = out.clampedToExtent().applyingGaussianBlur(sigma: a ?? 12).cropped(to: extent)
            case "pixelate":
                let f = CIFilter.pixellate()
                f.inputImage = out.clampedToExtent(); f.scale = Float(a ?? 24); f.center = CGPoint(x: extent.midX, y: extent.midY)
                out = f.outputImage?.cropped(to: extent) ?? out
            case "mono": out = out.applyingFilter("CIPhotoEffectMono")
            case "noir": out = out.applyingFilter("CIPhotoEffectNoir")
            case "sepia":
                let f = CIFilter.sepiaTone(); f.inputImage = out; f.intensity = Float(a ?? 0.8); out = f.outputImage ?? out
            case "vignette":
                let f = CIFilter.vignette(); f.inputImage = out; f.intensity = Float(a ?? 1); f.radius = Float(max(extent.width, extent.height) / 400)
                out = f.outputImage?.cropped(to: extent) ?? out
            case "brightness", "contrast", "saturation":
                let f = CIFilter.colorControls()
                f.inputImage = out; f.brightness = 0; f.contrast = 1; f.saturation = 1
                if effect.type == "brightness" { f.brightness = Float(a ?? 0.1) }
                if effect.type == "contrast" { f.contrast = Float(a ?? 1.15) }
                if effect.type == "saturation" { f.saturation = Float(a ?? 1.3) }
                out = f.outputImage ?? out
            case "sharpen":
                let f = CIFilter.sharpenLuminance(); f.inputImage = out; f.sharpness = Float(a ?? 0.6); out = f.outputImage ?? out
            case "bloom":
                let f = CIFilter.bloom(); f.inputImage = out.clampedToExtent(); f.intensity = Float(a ?? 0.6)
                f.radius = Float(max(extent.width, extent.height) / 100)
                out = f.outputImage?.cropped(to: extent) ?? out
            case "chroma":
                out = keyed(out, color: VideoColor(effect.color) ?? VideoColor(r: 0, g: 0.8, b: 0.2, a: 1), tolerance: a ?? 0.12)
            default:
                break
            }
        }
        return out
    }

    /// Takes out the colour of a green (or other) screen: hues near it, when
    /// saturated enough, go transparent.
    private func keyed(_ image: CIImage, color: VideoColor, tolerance: Double) -> CIImage {
        lock.lock()
        let cube: Data
        if let hit = cubes[color] { cube = hit } else {
            let size = 48
            var data = [Float](repeating: 0, count: size * size * size * 4)
            let target = hue(color.r, color.g, color.b)
            var i = 0
            for b in 0..<size { for g in 0..<size { for r in 0..<size {
                let rf = Double(r) / Double(size - 1), gf = Double(g) / Double(size - 1), bf = Double(b) / Double(size - 1)
                let h = hue(rf, gf, bf), mx = max(rf, gf, bf), mn = min(rf, gf, bf), sat = mx > 0 ? (mx - mn) / mx : 0
                var d = abs(h.hue - target.hue); d = min(d, 1 - d)
                let alpha = sat > 0.28 && mx > 0.15 ? min(1, max(0, (d - tolerance) / 0.06)) : 1
                data[i] = Float(rf * alpha); data[i + 1] = Float(gf * alpha); data[i + 2] = Float(bf * alpha); data[i + 3] = Float(alpha)
                i += 4
            } } }
            cube = data.withUnsafeBufferPointer { Data(buffer: $0) }
            cubes[color] = cube
        }
        lock.unlock()
        let f = CIFilter.colorCube()
        f.inputImage = image
        f.cubeDimension = 48
        f.cubeData = cube
        return f.outputImage ?? image
    }

    private func hue(_ r: Double, _ g: Double, _ b: Double) -> (hue: Double, sat: Double) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        guard d > 0 else { return (0, 0) }
        var h: Double
        if mx == r { h = (g - b) / d } else if mx == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
        h /= 6; if h < 0 { h += 1 }
        return (h, mx > 0 ? d / mx : 0)
    }
}
