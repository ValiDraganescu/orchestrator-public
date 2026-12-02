import SwiftUI

/// Paints the landscape into a Canvas, back to front: sky, stars, sun or
/// moon, clouds, mountains, land, the tree line, the lake (with the house
/// and tree reflected in it), the house, the tree, and the grass in front.
public struct LandscapePainter {
    public let gc: GraphicsContext
    public let size: CGSize
    public let palette: ScenePalette
    public let context: SceneContext

    private var w: CGFloat { size.width }
    private var h: CGFloat { size.height }
    private var horizon: CGFloat { h * 0.57 }
    private var lakeTop: CGFloat { horizon + h * 0.075 }
    private var lakeBottom: CGFloat { horizon + h * 0.17 }
    private var overcast: Double { ScenePalette.overcast(context.kind) }

    private var houseX: CGFloat { w * 0.56 }
    private var houseBase: CGFloat { horizon + h * 0.05 }
    private var houseWidth: CGFloat { w * 0.27 }
    private var treeX: CGFloat { w * 0.22 }
    private var treeBase: CGFloat { horizon + h * 0.055 }
    private var treeHeight: CGFloat { w * 0.4 }

    public func paint() {
        sky()
        if context.phase == .night && overcast < 0.4 { stars() }
        if overcast < 0.6 { sunOrMoon() }
        clouds()
        mountains()
        land()
        treeLine()
        lake()
        house(in: gc)
        tree(in: gc)
        grass()
    }

    // MARK: - Sky

    private func sky() {
        let rect = CGRect(x: 0, y: 0, width: w, height: horizon + 2)
        gc.fill(Path(rect), with: .linearGradient(
            Gradient(stops: [.init(color: palette.skyTop.color, location: 0),
                             .init(color: palette.skyMid.color, location: 0.55),
                             .init(color: palette.skyHorizon.color, location: 1)]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)))
    }

    private func stars() {
        for i in 0..<90 {
            let seed = Double(i) * 3.17
            let x = Noise.unit(seed) * w
            let y = Noise.unit(seed * 1.9) * horizon * 0.8
            let r = 0.5 + Noise.unit(seed * 2.7) * 1.1
            let alpha = 0.3 + Noise.unit(seed * 4.3) * 0.6
            gc.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                    with: .color(.white.opacity(alpha * (1 - overcast))))
        }
    }

    private func sunOrMoon() {
        let center: CGPoint
        let radius: CGFloat
        switch context.phase {
        case .day: center = CGPoint(x: w * 0.8, y: h * 0.3); radius = w * 0.06
        case .dawn, .dusk: center = CGPoint(x: w * 0.82, y: horizon - h * 0.035); radius = w * 0.09
        case .night: center = CGPoint(x: w * 0.8, y: h * 0.27); radius = w * 0.055
        }
        let fade = 1 - overcast * 1.4
        let body = palette.bodyLight.color
        gc.drawLayer { layer in
            layer.addFilter(.blur(radius: radius * 0.9))
            layer.fill(Path(ellipseIn: CGRect(x: center.x - radius * 2, y: center.y - radius * 2,
                                              width: radius * 4, height: radius * 4)),
                       with: .color(body.opacity(0.35 * fade)))
        }
        gc.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                with: .color(body.opacity(0.9 * fade)))
    }

    private func clouds() {
        let count = context.kind == .clear ? 3 : 7
        let tone: Color = context.phase == .night ? Color(white: 0.55) : .white
        let alpha = (context.kind == .clear ? 0.25 : 0.3 + overcast * 0.3) * (context.phase == .night ? 0.35 : 1)
        gc.drawLayer { layer in
            layer.addFilter(.blur(radius: 18))
            for i in 0..<count {
                let seed = Double(i) * 9.71 + 1
                let cx = Noise.unit(seed) * w * 1.1 - w * 0.05
                let cy = h * (0.12 + Noise.unit(seed * 1.3) * 0.36)
                let cw = w * (0.25 + Noise.unit(seed * 2.2) * 0.35)
                for puff in 0..<4 {
                    let p = Double(puff)
                    let pw = cw * (0.45 + Noise.unit(seed + p) * 0.35)
                    let ph = pw * 0.42
                    let px = cx + (p - 1.5) * cw * 0.22
                    let py = cy - Noise.unit(seed * 3 + p) * ph * 0.4
                    layer.fill(Path(ellipseIn: CGRect(x: px - pw / 2, y: py - ph / 2, width: pw, height: ph)),
                               with: .color(tone.opacity(alpha)))
                }
            }
        }
    }

    // MARK: - Land

    private func mountains() {
        ridge(base: horizon + 2, peak: h * 0.07, seed: 1.3, color: palette.mountains, jag: 9)
        ridge(base: horizon + 2, peak: h * 0.035, seed: 7.9,
              color: palette.mountains.mix(palette.groundFar, 0.35).scaled(0.92), jag: 6)
    }

    private func ridge(base: CGFloat, peak: CGFloat, seed: Double, color: RGB, jag: Int) {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: base))
        let steps = jag * 4
        for i in 0...steps {
            let x = CGFloat(i) / CGFloat(steps) * w
            let wave = sin(Double(i) / Double(steps) * .pi * 2.2 + seed) * 0.5 + 0.5
            let jitter = Noise.unit(seed * 10 + Double(i)) * 0.35
            path.addLine(to: CGPoint(x: x, y: base - peak * CGFloat(wave * 0.75 + jitter)))
        }
        path.addLine(to: CGPoint(x: w, y: base))
        path.closeSubpath()
        gc.fill(path, with: .color(color.color))
    }

    private func land() {
        let rect = CGRect(x: 0, y: horizon, width: w, height: h - horizon)
        gc.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [palette.groundFar.color, palette.groundNear.color]),
            startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: h)))
    }

    /// Small trees along the horizon.
    private func treeLine() {
        let base = palette.groundFar.mix(palette.mountains, 0.3).scaled(0.7)
        for i in 0..<34 {
            let seed = Double(i) * 5.3
            let x = Noise.unit(seed) * w
            if abs(x - houseX) < houseWidth * 0.7 { continue }
            let r = w * (0.012 + Noise.unit(seed * 2) * 0.016)
            let y = horizon + h * 0.004
            let rect = CGRect(x: x - r, y: y - r * 2.2, width: r * 2, height: r * 2.4)
            gc.fill(Path(ellipseIn: rect), with: .color(base.scaled(0.9 + Noise.unit(seed * 3) * 0.2).color))
        }
    }

    private var lakePath: Path {
        var path = Path()
        path.move(to: CGPoint(x: -10, y: lakeTop + h * 0.01))
        path.addCurve(to: CGPoint(x: w + 10, y: lakeTop),
                      control1: CGPoint(x: w * 0.3, y: lakeTop - h * 0.012),
                      control2: CGPoint(x: w * 0.7, y: lakeTop + h * 0.014))
        path.addLine(to: CGPoint(x: w + 10, y: lakeBottom - h * 0.02))
        path.addCurve(to: CGPoint(x: -10, y: lakeBottom),
                      control1: CGPoint(x: w * 0.65, y: lakeBottom + h * 0.02),
                      control2: CGPoint(x: w * 0.3, y: lakeBottom - h * 0.03))
        path.closeSubpath()
        return path
    }

    private func lake() {
        let path = lakePath
        gc.fill(path, with: .linearGradient(
            Gradient(colors: [palette.skyHorizon.scaled(0.92).color, palette.skyMid.scaled(0.8).color]),
            startPoint: CGPoint(x: 0, y: lakeTop), endPoint: CGPoint(x: 0, y: lakeBottom)))
        var reflection = gc
        reflection.clip(to: path)
        reflection.opacity = 0.32
        reflection.translateBy(x: 0, y: lakeTop * 2 - h * 0.01)
        reflection.scaleBy(x: 1, y: -1)
        house(in: reflection)
        tree(in: reflection)
        var ripples = Path()
        for i in 0..<26 {
            let seed = Double(i) * 2.9
            let y = lakeTop + (lakeBottom - lakeTop) * CGFloat(Noise.unit(seed))
            let x = Noise.unit(seed * 1.7) * w
            let len = w * (0.04 + Noise.unit(seed * 3.1) * 0.12)
            ripples.move(to: CGPoint(x: x, y: y))
            ripples.addLine(to: CGPoint(x: x + len, y: y))
        }
        var ripplesContext = gc
        ripplesContext.clip(to: path)
        ripplesContext.stroke(ripples, with: .color(.white.opacity(0.18)), lineWidth: 1)
    }

    // MARK: - House

    private func house(in gc: GraphicsContext) {
        let W = houseWidth
        let cx = houseX - W * 0.08
        let base = houseBase
        let wallH = W * 0.42
        let roofH = W * 0.3
        let gw = W * 0.42
        let sw = W * 0.58
        let eaves = base - wallH
        let apex = CGPoint(x: cx + gw / 2, y: eaves - roofH)

        // Side wall, then the gable end.
        gc.fill(Path(CGRect(x: cx - sw, y: eaves, width: sw, height: wallH)), with: .color(palette.wallsShade.color))
        var gable = Path()
        gable.move(to: CGPoint(x: cx, y: base))
        gable.addLine(to: CGPoint(x: cx, y: eaves))
        gable.addLine(to: apex)
        gable.addLine(to: CGPoint(x: cx + gw, y: eaves))
        gable.addLine(to: CGPoint(x: cx + gw, y: base))
        gable.closeSubpath()
        gc.fill(gable, with: .color(palette.walls.color))

        // Plank lines on the gable.
        var planks = Path()
        var y = eaves - roofH * 0.6
        while y < base {
            planks.move(to: CGPoint(x: cx, y: y))
            planks.addLine(to: CGPoint(x: cx + gw, y: y))
            y += W * 0.035
        }
        var plankContext = gc
        plankContext.clip(to: gable)
        plankContext.stroke(planks, with: .color(.black.opacity(0.08)), lineWidth: 0.6)

        // Chimney, roof, snow.
        let chimney = CGRect(x: cx - sw * 0.7, y: eaves - roofH * 0.95, width: W * 0.05, height: roofH * 0.6)
        gc.fill(Path(chimney), with: .color(palette.roof.scaled(0.9).color))
        let back = CGPoint(x: apex.x - sw - W * 0.03, y: apex.y)
        var roof = Path()
        roof.move(to: CGPoint(x: apex.x + W * 0.015, y: apex.y - W * 0.01))
        roof.addLine(to: back)
        roof.addLine(to: CGPoint(x: cx - sw - W * 0.05, y: eaves + W * 0.02))
        roof.addLine(to: CGPoint(x: cx + W * 0.01, y: eaves + W * 0.02))
        roof.closeSubpath()
        gc.fill(roof, with: .color(palette.roof.color))
        var trim = Path()
        trim.move(to: CGPoint(x: cx - W * 0.01, y: eaves + W * 0.02))
        trim.addLine(to: apex)
        trim.addLine(to: CGPoint(x: cx + gw + W * 0.02, y: eaves + W * 0.02))
        gc.stroke(trim, with: .color(palette.roof.scaled(0.8).color), lineWidth: W * 0.022)
        if context.snowyGround {
            var snow = Path()
            snow.move(to: CGPoint(x: apex.x + W * 0.015, y: apex.y - W * 0.012))
            snow.addLine(to: back)
            snow.addLine(to: CGPoint(x: back.x - W * 0.015, y: back.y + roofH * 0.35))
            snow.addLine(to: CGPoint(x: apex.x - W * 0.03, y: apex.y + roofH * 0.35))
            snow.closeSubpath()
            gc.fill(snow, with: .color(palette.snow.color))
        }

        // Door and windows.
        let door = CGRect(x: cx + gw * 0.38, y: base - wallH * 0.55, width: gw * 0.24, height: wallH * 0.55)
        gc.fill(Path(door), with: .color(palette.roof.scaled(0.85).color))
        let windowSize = CGSize(width: W * 0.09, height: W * 0.1)
        for fx in [0.25, 0.62] {
            let rect = CGRect(x: cx - sw + sw * fx, y: eaves + wallH * 0.28, width: windowSize.width, height: windowSize.height)
            window(rect, in: gc)
        }
        window(CGRect(x: apex.x - W * 0.035, y: eaves - roofH * 0.45, width: W * 0.07, height: W * 0.08), in: gc)
    }

    private func window(_ rect: CGRect, in gc: GraphicsContext) {
        if palette.windows.r > 0.9 {
            gc.drawLayer { glow in
                glow.addFilter(.blur(radius: rect.width * 0.6))
                glow.fill(Path(rect.insetBy(dx: -rect.width * 0.3, dy: -rect.height * 0.3)),
                          with: .color(palette.windows.color.opacity(0.6)))
            }
        }
        gc.fill(Path(rect), with: .color(palette.windows.color))
        var bars = Path()
        bars.move(to: CGPoint(x: rect.midX, y: rect.minY))
        bars.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        bars.move(to: CGPoint(x: rect.minX, y: rect.midY))
        bars.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        gc.stroke(bars, with: .color(palette.roof.color), lineWidth: 1)
        gc.stroke(Path(rect), with: .color(palette.roof.color), lineWidth: 1.2)
    }

    // MARK: - Tree

    private func tree(in gc: GraphicsContext) {
        let H = treeHeight
        let x = treeX
        let base = treeBase
        var trunk = Path()
        trunk.move(to: CGPoint(x: x - H * 0.035, y: base))
        trunk.addQuadCurve(to: CGPoint(x: x - H * 0.012, y: base - H * 0.6),
                           control: CGPoint(x: x - H * 0.01, y: base - H * 0.3))
        trunk.addLine(to: CGPoint(x: x + H * 0.014, y: base - H * 0.6))
        trunk.addQuadCurve(to: CGPoint(x: x + H * 0.04, y: base),
                           control: CGPoint(x: x + H * 0.012, y: base - H * 0.3))
        trunk.closeSubpath()
        gc.fill(trunk, with: .color(palette.trunk.color))
        let bare = palette.canopy.isEmpty
        branches(in: gc, from: CGPoint(x: x, y: base - H * 0.5), angle: -.pi / 2,
                 length: H * (bare ? 0.2 : 0.13), depth: bare ? 5 : 3)

        guard !palette.canopy.isEmpty else {
            if context.snowyGround {
                for i in 0..<30 {
                    let seed = Double(i) * 4.1
                    let px = x + (Noise.unit(seed) - 0.5) * H * 0.7
                    let py = base - H * (0.5 + Noise.unit(seed * 1.3) * 0.45)
                    gc.fill(Path(ellipseIn: CGRect(x: px, y: py, width: 3, height: 2)), with: .color(palette.snow.color))
                }
            }
            return
        }
        let center = CGPoint(x: x, y: base - H * 0.74)
        // Puffs on two rings plus the middle, back to front, lighter on top.
        var puffs: [(CGPoint, CGFloat)] = []
        for (ring, count, reach, size) in [(0, 9, 0.27, 0.15), (1, 6, 0.14, 0.17), (2, 1, 0.0, 0.2)] {
            for i in 0..<count {
                let seed = Double(ring * 10 + i) * 6.7 + 2
                let angle = Double(i) / Double(count) * .pi * 2 + Noise.unit(seed) * 0.5
                let r = H * CGFloat(size * (0.85 + Noise.unit(seed * 2.1) * 0.3))
                let p = CGPoint(x: center.x + CGFloat(cos(angle)) * H * CGFloat(reach) * 1.2,
                                y: center.y + CGFloat(sin(angle)) * H * CGFloat(reach) * 0.75)
                puffs.append((p, r))
            }
        }
        for (i, puff) in puffs.enumerated() {
            let (p, r) = puff
            let tone = palette.canopy[i % palette.canopy.count]
            let shade = 1.1 - Double((p.y - center.y + H * 0.25) / (H * 0.5)) * 0.3
            gc.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 1.8)),
                    with: .color(tone.scaled(shade).color))
        }
        // Leaf speckle: small light and dark dabs break up the round puffs.
        for i in 0..<70 {
            let seed = Double(i) * 3.91 + 5
            let angle = Noise.unit(seed) * .pi * 2
            let reach = sqrt(Noise.unit(seed * 1.7))
            let p = CGPoint(x: center.x + CGFloat(cos(angle) * reach) * H * 0.4,
                            y: center.y + CGFloat(sin(angle) * reach) * H * 0.27)
            let r = H * CGFloat(0.012 + Noise.unit(seed * 2.3) * 0.02)
            let tone = palette.canopy[i % palette.canopy.count].scaled(p.y < center.y ? 1.18 : 0.82)
            gc.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2.2, height: r * 1.6)),
                    with: .color(tone.color.opacity(0.8)))
        }
        // Fallen leaves or petals under the tree.
        if context.season == .autumn || context.season == .spring {
            for i in 0..<26 {
                let seed = Double(i) * 8.3
                let px = x + (Noise.unit(seed) - 0.5) * H * 0.9
                let py = base + (Noise.unit(seed * 1.9) - 0.3) * H * 0.06
                gc.fill(Path(ellipseIn: CGRect(x: px, y: py, width: 3, height: 2)),
                        with: .color(palette.canopy[i % palette.canopy.count].color))
            }
        }
    }

    private func branches(in gc: GraphicsContext, from start: CGPoint, angle: Double, length: CGFloat, depth: Int) {
        guard depth > 0 else { return }
        let end = CGPoint(x: start.x + CGFloat(cos(angle)) * length, y: start.y + CGFloat(sin(angle)) * length)
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        gc.stroke(path, with: .color(palette.trunk.color), style: StrokeStyle(lineWidth: CGFloat(depth) * 0.9, lineCap: .round))
        let spread = 0.45 + Noise.unit(Double(depth) * 3.3 + Double(start.x)) * 0.2
        branches(in: gc, from: end, angle: angle - spread, length: length * 0.72, depth: depth - 1)
        branches(in: gc, from: end, angle: angle + spread, length: length * 0.72, depth: depth - 1)
    }

    // MARK: - Foreground

    private func grass() {
        let top = lakeBottom - h * 0.01
        var blades = Path()
        var light = Path()
        for i in 0..<420 {
            let seed = Double(i) * 1.618
            let x = Noise.unit(seed) * w
            let depth = CGFloat(Noise.unit(seed * 2.3))
            let y = top + depth * (h - top) + 6
            let height = h * (0.02 + 0.05 * depth) * CGFloat(0.6 + Noise.unit(seed * 3.7) * 0.6)
            let lean = (Noise.unit(seed * 4.9) - 0.5) * height * 0.6
            var blade = Path()
            blade.move(to: CGPoint(x: x, y: y))
            blade.addQuadCurve(to: CGPoint(x: x + lean, y: y - height), control: CGPoint(x: x, y: y - height * 0.6))
            if i % 3 == 0 { light.addPath(blade) } else { blades.addPath(blade) }
        }
        // Grass along the lake's far shore.
        for i in 0..<120 {
            let seed = Double(i) * 2.414
            let x = Noise.unit(seed) * w
            let y = lakeTop + h * 0.006
            let height = h * (0.008 + Noise.unit(seed * 2) * 0.014)
            blades.move(to: CGPoint(x: x, y: y))
            blades.addLine(to: CGPoint(x: x + (Noise.unit(seed * 3) - 0.5) * 4, y: y - height))
        }
        gc.stroke(blades, with: .color(palette.blades.scaled(0.85).color), lineWidth: 1.4)
        gc.stroke(light, with: .color(palette.blades.scaled(1.12).color), lineWidth: 1.2)
        if context.season == .spring && !context.snowyGround {
            for i in 0..<40 {
                let seed = Double(i) * 7.77
                let x = Noise.unit(seed) * w
                let y = top + CGFloat(Noise.unit(seed * 1.5)) * (h - top)
                let tone: RGB = i % 2 == 0 ? RGB(1, 0.9, 0.95) : RGB(1, 0.85, 0.4)
                gc.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 4, height: 4)), with: .color(tone.color))
            }
        }
    }
}
