import OrchestratorWeather
import QuartzCore

/// Rain or snow (`PrecipitationParticle`) in `CAEmitterLayer`s. Coordinates
/// are Core Animation's own: y up, so the sky is at `bounds.maxY`.
///
/// Sizes follow the iPhone's `PrecipitationLayer`: the same density of
/// streaks or flakes (the phone's count per 393 pt of width, at any
/// height), the same speeds, slant, sizes and opacities. A resize moves the
/// emitters and resets their rates; nothing restarts.
final class PrecipitationEmitterLayer: WeatherMotionLayer {
    private var particle: PrecipitationParticle?
    private var emitters: [CAEmitterLayer] = []
    /// New emitters start full (their clock set back one lifetime) once they have a size.
    private var needsPrefill = false

    func configure(_ new: PrecipitationParticle) {
        guard new != particle else { return }
        particle = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rebuild()
        CATransaction.commit()
    }

    override func layoutMotion() { layoutEmitters() }

    private func rebuild() {
        emitters.forEach { $0.removeFromSuperlayer() }
        emitters = []
        switch particle {
        case nil: return
        case .rain:
            let emitter = CAEmitterLayer()
            emitter.emitterShape = .line
            emitter.renderMode = .unordered
            emitter.emitterCells = [Self.rainCell]
            emitters = [emitter]
        case .snow:
            // An emitter cell can't sway, so the flakes are four groups, each
            // its own emitter swaying ±18 pt at its own phase (the iPhone
            // sways every flake by sin(t · 0.8 + seed) · 18).
            for group in 0..<Self.snowGroups {
                let emitter = CAEmitterLayer()
                emitter.emitterShape = .line
                emitter.renderMode = .unordered
                // Same cells and seed would give four copies of one flake pattern.
                emitter.seed = UInt32(group) * 7_919 + 17
                emitter.emitterCells = [Self.snowCell]
                let sway = CABasicAnimation(keyPath: "transform.translation.x")
                sway.fromValue = -18.0
                sway.toValue = 18.0
                sway.duration = .pi / 0.8
                sway.autoreverses = true
                sway.repeatCount = .infinity
                sway.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sway.timeOffset = Double(group) / Double(Self.snowGroups) * 2 * sway.duration
                sway.isRemovedOnCompletion = false
                emitter.add(sway, forKey: "sway")
                emitters.append(emitter)
            }
        }
        emitters.forEach(addSublayer)
        needsPrefill = true
        layoutEmitters()
    }

    /// Spreads the emitters over the top edge and sets their rates so the
    /// count on screen matches the iPhone's at this height.
    private func layoutEmitters() {
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0, let particle, !emitters.isEmpty else { return }
        let prefill = needsPrefill
        needsPrefill = false
        let now = convertTime(CACurrentMediaTime(), from: nil)
        switch particle {
        case .rain(let heavy):
            let emitter = emitters[0]
            let count: Double = (heavy ? 90 : 45) * Self.widthFactor(w)
            // The iPhone spreads streaks over the width + 60 pt and slants them
            // 0.08 pt left per pt down; the line also covers what slides in from the right.
            let span = w + 60 + h * Self.rainSlant
            emitter.frame = bounds
            emitter.emitterPosition = CGPoint(x: span / 2, y: h + Self.rainLength)
            emitter.emitterSize = CGSize(width: span, height: 0)
            let travel = h + Self.rainLength * 2
            let lifetime = travel / (Self.rainSpeed - Self.rainSpeedRange)
            // On screen = birth rate × time on screen; each streak crosses in travel / speed.
            let rate = count * Self.rainSpeed / travel * Double(span / (w + 60))
            Self.setCell(emitter, birthRate: Float(rate), lifetime: Float(lifetime))
            if prefill { emitter.beginTime = now - Double(lifetime) }
        case .snow:
            let travel = h + 20
            let lifetime = travel / (Self.snowSpeed - Self.snowSpeedRange)
            let rate = 70 * Self.widthFactor(w) * Self.snowSpeed / travel / Double(emitters.count)
            for emitter in emitters {
                emitter.frame = bounds
                emitter.emitterPosition = CGPoint(x: w / 2, y: h + 10)
                emitter.emitterSize = CGSize(width: w + 40, height: 0)
                Self.setCell(emitter, birthRate: Float(rate), lifetime: Float(lifetime))
                if prefill { emitter.beginTime = now - Double(lifetime) }
            }
        }
    }

    private static func setCell(_ emitter: CAEmitterLayer, birthRate: Float, lifetime: Float) {
        guard let cell = emitter.emitterCells?.first else { return }
        // Cells are copied in; a changed rate only takes on a fresh array.
        cell.birthRate = birthRate
        cell.lifetime = lifetime
        emitter.emitterCells = [cell]
    }

    /// The iPhone's counts are for one phone-wide screen (393 pt); a wider
    /// pane gets as many more, so rain is as dense as on the phone.
    static func widthFactor(_ width: CGFloat) -> Double { max(1, Double(width / 393)) }

    static let rainSlant: CGFloat = 0.08
    static let rainLength: CGFloat = 26
    static let rainSpeed: CGFloat = 900
    static let rainSpeedRange: CGFloat = 200
    static let snowSpeed: CGFloat = 50
    static let snowSpeedRange: CGFloat = 20
    static let snowGroups = 4

    /// A white streak 20 pt long, 1.2 pt wide, slanted as it falls; drawn at 35 %.
    private static var rainCell: CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = rainImage
        cell.contentsScale = 2
        cell.color = CGColor(gray: 1, alpha: 0.35)
        cell.velocity = rainSpeed
        cell.velocityRange = rainSpeedRange
        // Down and a little to the left. On a `.line` emitter the angle is
        // measured from the line's normal: 0 falls straight down (−y), +π/2 goes right.
        cell.emissionLongitude = -atan(rainSlant)
        cell.emissionRange = 0
        // 14 – 26 pt long.
        cell.scale = 1
        cell.scaleRange = 0.3
        return cell
    }

    /// A white flake 1.5 – 4 pt in radius at 75 %, falling 30 – 70 pt/s.
    private static var snowCell: CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = flakeImage
        cell.contentsScale = 2
        cell.color = CGColor(gray: 1, alpha: 0.75)
        cell.velocity = snowSpeed
        cell.velocityRange = snowSpeedRange
        // Straight down on a `.line` emitter (see `rainCell`).
        cell.emissionLongitude = 0
        cell.emissionRange = 0.15
        // The image is 4 pt in radius: 2.75 ± 1.25 pt.
        cell.scale = 0.69
        cell.scaleRange = 0.31
        return cell
    }

    private static let rainImage: CGImage? = {
        let length: CGFloat = 20, scale: CGFloat = 2
        let width = 1.2 + length * rainSlant + 2
        return image(width: width, height: length, scale: scale) { gc in
            gc.setStrokeColor(CGColor(gray: 1, alpha: 1))
            gc.setLineWidth(1.2)
            gc.setLineCap(.round)
            // y up: the top end sits right of the bottom end.
            gc.move(to: CGPoint(x: 1 + length * rainSlant, y: length - 0.6))
            gc.addLine(to: CGPoint(x: 1, y: 0.6))
            gc.strokePath()
        }
    }()

    private static let flakeImage: CGImage? = image(width: 8, height: 8, scale: 2) { gc in
        gc.setFillColor(CGColor(gray: 1, alpha: 1))
        gc.fillEllipse(in: CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    private static func image(width: CGFloat, height: CGFloat, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        guard let gc = CGContext(data: nil, width: Int((width * scale).rounded(.up)), height: Int((height * scale).rounded(.up)),
                                 bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        gc.scaleBy(x: scale, y: scale)
        draw(gc)
        return gc.makeImage()
    }
}
