import Foundation
import simd

/// The sea horses of the Sea Floor. Each holds on to a kelp's stipe with its tail wound round it, upright beside it,
/// and sways with it; after a while it lets go, swims to a stipe in another stand of kelp, and takes hold there.
/// A sea horse swims upright and slowly, driven by the fan on its back, which flutters; its breast fins steer.
/// It keeps clear of the rocks and corals by going over them: its way is laid out before it sets off (plan), a
/// straight line seen from above, arched as high as it must be for the water to be open all along it.
/// Where the stipe is at any moment is worked out here as the plants' shader does it (sbPlantVertex), from the
/// stipes' middle lines (Assets/plant7.stipes, written by make_plants.py): so the tail stays on the stipe as it sways.
/// Moved on with the fish (SeabedShoal.update), drawn after the crabs from Assets/seahorse0.mesh (make_seahorse.py)
/// by the fishes' shaders: sbHorseMove curls the tail or winds it round the stipe and flutters the fins, sbReefPaint
/// paints it.
final class SeabedHorses {
    /// A place to hold on: which kelp, which of its stipes, and how far up it (counted in the points of its middle line).
    struct Hold: Equatable { var kelp: Int, stipe: Int; var at: Float }
    /// A way through the water: straight from a to b, arched so high over that line.
    struct Way { var a: SIMD3<Float>, b: SIMD3<Float>; var arch: Float, long: Float }
    struct Horse {
        var p: SIMD3<Float>                    // where it is when it is free: the foot of its upright (the model's y = 0)
        var yaw: Float, lean: Float = 0        // the way it faces; how far it leans forward as it swims
        var speed: Float = 0
        var beat: Float, amp: Float = 0.15     // where its back fin is in its flutter, and how hard it flutters, 0 ... 1
        var held: Float = 1                    // 0 free ... 1 its tail wound round the stipe
        var size: Float, seed: Float           // its height (m); its own number (its colours)
        var hold: Hold
        var next: Hold? = nil
        var state = 0                          // 0 holding on, 1 letting go, 2 swimming, 3 taking hold
        var left: Float                        // how long it stays in that state
        var way: Way? = nil
        var gone: Float = 0                    // how far along its way it has come (m)
        var pace: Float
        var hand: Float = 1                    // 1: its tail winds to its right side; -1: mirrored, to its left
    }
    var horses: [Horse] = []
    /// The sea horses nearest the eye, as they were last drawn: each one's middle and how wide the kelp gives way
    /// before it (the shaders' SbScene.parted, which sbPlantVertex reads; Renderer hands it over).
    var parted: [SIMD4<Float>] = []
    static let partings = 12
    private var was: [Horse] = [], was2: [Horse] = []
    /// How strongly the water moves the plants (the scene's weather, as the shaders have it: Renderer sets it).
    var sway: Float = 1

    private struct Kelp { var place: SIMD4<Float>, r0: SIMD3<Float>, r1: SIMD3<Float>, r2: SIMD3<Float> }
    private var kelp: [Kelp] = []
    private var stipes: [[SIMD3<Float>]] = []
    private var far: Float = 3.3
    /// Every blade of the kelp's model: its middle line in four points, and its width.
    private var blades: [(line: [SIMD3<Float>], wide: Float)] = []
    private var holds: [(hold: Hold, at: SIMD3<Float>, seen: Float)] = []        // seen: how likely the eye is to see one there, 0 ... 1
    private var state: UInt64 = 1
    // (for --fishcheck)
    var moves = 0, swum: Float = 0, holding: Float = 0, time: Float = 0, tight: Float = 9, stayed = 0, clear: Float = 0

    private func rnd() -> Float {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24)
    }
    private func between(_ a: Float, _ b: Float) -> Float { a + (b - a) * rnd() }
    private func turned(_ a: Float) -> Float { a - 2 * .pi * (a / (2 * .pi)).rounded() }
    private func eased(_ x: Float) -> Float { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }
    /// The moment as the shaders count it (Renderer's Uniforms.time).
    static func shaderTime(_ time: Double) -> Float { Float(time.truncatingRemainder(dividingBy: 14_400) + 400) }

    // MARK: The tail, as the shader bends it (sbHorseTail: the same numbers)

    static let tail: Float = 0.72, lean: Float = 0.24, reach: Float = 0.40, base = SIMD3<Float>(-0.050, 0.400, 0)
    private static func spin(_ v: SIMD3<Float>, _ w: SIMD3<Float>) -> SIMD3<Float> {
        let a = simd_length(w)
        guard a > 1e-6 else { return v }
        let k = w / a
        return v * cos(a) + simd_cross(k, v) * sin(a) + k * simd_dot(k, v) * (1 - cos(a))
    }
    /// Where the tail's middle line is, so far along it (0 ... 1), wound round a stipe so thick (hold: the winding's
    /// radius); in the model's units, from the model's origin.
    private static func wound(_ u: Float, hold: Float) -> SIMD3<Float> {
        var d = SIMD3<Float>(-sin(lean), -cos(lean), 0), p = base
        let du = u / 20
        for i in 0..<20 {
            let um = (Float(i) + 0.5) * du
            let w = (um < reach ? SIMD3<Float>(0.5701, -0.1395, 0.8096) * (1.5548 / reach) : SIMD3<Float>(0, 0.9781 * tail / hold, 0)) * (0.5 * du)
            d = spin(d, w); p += d * (tail * du); d = spin(d, w)
        }
        return p
    }
    private var middles: [Int: SIMD3<Float>] = [:]
    /// The middle of the tail's winding: where the stipe must pass (in the model's units), for a winding so wide (in thousandths).
    private func middle(_ thousandths: Int) -> SIMD3<Float> {
        if let m = middles[thousandths] { return m }
        let hold = Float(thousandths) / 1000, turn = 2 * Float.pi / (0.9781 * SeabedHorses.tail / hold)      // (one turn takes so much of the tail)
        var sum = SIMD3<Float>.zero
        for k in 0..<24 { sum += SeabedHorses.wound(SeabedHorses.reach + min(turn, 1 - SeabedHorses.reach) * (Float(k) + 0.5) / 24, hold: hold) }
        middles[thousandths] = sum / 24
        return sum / 24
    }

    // MARK: The kelp

    /// A point of a kelp's stipe and the way the stipe runs there, at the shaders' moment t: as sbPlantVertex moves it.
    private func stem(_ h: Hold, _ t: Float) -> (at: SIMD3<Float>, way: SIMD3<Float>, thick: Float) {
        let k = kelp[h.kelp], line = stipes[h.stipe], a = k.place
        let surge = SIMD2(0.40 + sin(t * 0.85 + a.x * 0.7 + a.z * 0.4) + 0.35 * sin(t * 0.37 + a.x * 0.3 + 2.0) + 0.20 * sin(t * 1.9 + a.x * 2.3 - a.z * 1.3),
                          0.4 * sin(t * 0.61 + a.z * 0.9 + 1.7)) * sway
        let flow = k.r0 * surge.x + k.r2 * surge.y, phase = Float(h.stipe) / Float(stipes.count)
        func point(_ f: Float) -> SIMD3<Float> {
            let i = min(max(Int(f), 0), line.count - 2)
            var q = line[i] + (line[i + 1] - line[i]) * (f - Float(i))
            let along = simd_length(q) / far
            let own = SIMD2(sin(t * 0.9 - along * 7 + phase * 50), cos(t * 0.7 - along * 5 + phase * 37))
            let b = (SIMD2(flow.x, flow.z) + 0.30 * own) * along * 0.15, ang = simd_length(b)
            if ang > 1e-5 {
                let axis = SIMD3(b.y, 0, -b.x) / ang
                q = q * cos(ang) + simd_cross(axis, q) * sin(ang) + axis * simd_dot(axis, q) * (1 - cos(ang))
            }
            let s = q * a.w
            return SIMD3(simd_dot(k.r0, s), simd_dot(k.r1, s), simd_dot(k.r2, s)) + SIMD3(a.x, a.y, a.z)
        }
        let at = point(h.at), up = point(h.at + 0.5) - point(h.at - 0.5)
        let part = h.at / Float(line.count - 1)
        return (at, simd_length(up) > 1e-6 ? simd_normalize(up) : SIMD3(0, 1, 0), 0.0085 * (1 - 0.5 * part * part) * a.w)
    }

    /// A sea horse holding on there, facing so: where it is, how it stands, and how wide its tail winds (thousandths
    /// of its height).
    private func seat(_ h: Hold, yaw: Float, size: Float, hand: Float, _ t: Float) -> (p: SIMD3<Float>, up: SIMD3<Float>, wide: Int) {
        let s = stem(h, t)
        let up = simd_normalize(SIMD3<Float>(0, 1, 0) * 0.2 + s.way * 0.8)
        let flat = SIMD3(cos(yaw), 0, sin(yaw)), ahead = simd_normalize(flat - up * simd_dot(flat, up)), side = simd_cross(ahead, up) * hand
        let wide = min(max(Int(((s.thick + 0.026 * size) / size * 1000).rounded()), 45), 140)
        let m = middle(wide)
        return (s.at - (ahead * m.x + up * m.y + side * m.z) * size, up, wide)
    }

    /// The way a sea horse holding on at q faces, to be on the eye's side of its stipe and seen from the side.
    private func profile(_ q: SIMD3<Float>, hand: Float) -> Float { atan2(q.x * hand, q.z * hand) }

    /// How far apart two stretches come: a to b, and c to d.
    private static func apart(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) -> Float {
        let u = b - a, v = d - c, w = a - c
        let uu = simd_dot(u, u), uv = simd_dot(u, v), vv = simd_dot(v, v), uw = simd_dot(u, w), vw = simd_dot(v, w), den = uu * vv - uv * uv
        var s = den > 1e-9 ? min(max((uv * vw - vv * uw) / den, 0), 1) : 0
        let t = vv > 1e-9 ? min(max((uv * s + vw) / vv, 0), 1) : 0
        s = uu > 1e-9 ? min(max((uv * t - uw) / uu, 0), 1) : 0
        return simd_distance(a + u * s, c + v * t)
    }
    /// How much of a sea horse holding on at q the eye would see past the kelp's blades (as they hang in still
    /// water), 0 ... 1: its head, its belly and its tail, each seen or not.
    private func shown(_ q: SIMD3<Float>, from eye: SIMD3<Float>) -> Float {
        let to = simd_normalize(SIMD3(eye.x - q.x, 0, eye.z - q.z))
        let head: SIMD3<Float> = q + to * 0.04 + SIMD3<Float>(0, 0.17, 0), belly: SIMD3<Float> = q + to * 0.05 + SIMD3<Float>(0, 0.08, 0)
        let end: SIMD3<Float> = q + to * 0.03 + SIMD3<Float>(0, -0.01, 0)
        let parts = [head, belly, end]
        var hidden = [false, false, false]
        for k in kelp where k.place.z < q.z + 0.8 {
            let f = min(k.place.z / max(q.z, 0.1), 1)
            guard abs(k.place.x - q.x * f) < 0.9 * k.place.w + 0.2 else { continue }
            for b in blades {
                var line: [SIMD3<Float>] = []
                for p in b.line {
                    let s = p * k.place.w
                    line.append(SIMD3(simd_dot(k.r0, s) + k.place.x, simd_dot(k.r1, s) + k.place.y, simd_dot(k.r2, s) + k.place.z))
                }
                guard line[0].z < q.z + 0.5 else { continue }
                let near: Float = 0.42 * b.wide * k.place.w + 0.015
                for n in 0..<3 where !hidden[n] {
                    for j in 0..<3 {
                        let d: Float = SeabedHorses.apart(eye, parts[n], line[j], line[j + 1])
                        if d < near { hidden[n] = true; break }
                    }
                }
            }
        }
        return Float(hidden.filter { !$0 }.count) / 3
    }

    /// The kelp of the scene, and where on it a sea horse can hold on in sight of the eye: taken anew when the scene changes.
    func survey(in shoal: SeabedShoal) {
        if stipes.isEmpty, let url = assetURL("plant7.stipes"), let data = try? Data(contentsOf: url), data.count >= 12 {
            data.withUnsafeBytes { raw in
                let count = Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)), points = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                guard count > 0, points > 1, raw.count >= 12 + count * points * 12 else { return }
                far = raw.loadUnaligned(fromByteOffset: 8, as: Float.self)
                stipes = (0..<count).map { s in (0..<points).map { i in
                    let at = 12 + (s * points + i) * 12
                    return SIMD3(raw.loadUnaligned(fromByteOffset: at, as: Float.self), raw.loadUnaligned(fromByteOffset: at + 4, as: Float.self), raw.loadUnaligned(fromByteOffset: at + 8, as: Float.self))
                } }
                var at = 12 + count * points * 12
                guard raw.count >= at + 4 else { return }
                let n = Int(raw.loadUnaligned(fromByteOffset: at, as: UInt32.self))
                at += 4
                guard raw.count >= at + n * 52 else { return }
                blades = (0..<n).map { b in
                    let from = at + b * 52
                    return ((0..<4).map { k in SIMD3(raw.loadUnaligned(fromByteOffset: from + k * 12, as: Float.self), raw.loadUnaligned(fromByteOffset: from + k * 12 + 4, as: Float.self), raw.loadUnaligned(fromByteOffset: from + k * 12 + 8, as: Float.self)) },
                            raw.loadUnaligned(fromByteOffset: from + 48, as: Float.self))
                }
            }
        }
        kelp = seabedPlantData.filter { $0.model == 7 }.map { Kelp(place: $0.data[0], r0: SIMD3($0.data[1].x, $0.data[1].y, $0.data[1].z), r1: SIMD3($0.data[2].x, $0.data[2].y, $0.data[2].z), r2: SIMD3($0.data[3].x, $0.data[3].y, $0.data[3].z)) }
        holds = []
        guard !stipes.isEmpty else { return }
        let was = sway
        sway = 0                                           // (as the stipes stand in still water)
        for (n, k) in kelp.enumerated() where k.place.z > 1.5 && k.place.z < 9.5 {
            for s in stipes.indices {
                var f: Float = 6
                while f < Float(stipes[s].count) * 0.86 {
                    let h = Hold(kelp: n, stipe: s, at: f), q = stem(h, 0).at
                    f += 2
                    guard q.z > 1.6, q.z < 9, abs(q.x) < 0.56 * q.z, abs(q.y - (shoal.eye - 0.07 * q.z)) < 0.36 * q.z, q.y < shoal.surface - 0.45,
                          q.y > shoal.height(q.x, q.z) + 0.22, shoal.gap(q).far > 0.20 else { continue }
                    holds.append((h, q, shoal.seen(q) ? pow(shown(q, from: SIMD3(0, shoal.eye, 0)), 2) : 0))
                }
            }
        }
        sway = was
    }

    /// Somewhere else to hold on: in sight rather than not, near the eye rather than far, away from the other sea
    /// horses, and (when it has a place already) in another stand of kelp.
    private func choose(for i: Int?) -> Int? {
        guard !holds.isEmpty else { return nil }
        let here = i.map { n in holds.first { $0.hold == horses[n].hold }?.at ?? horses[n].p }
        var taken: [SIMD3<Float>] = []
        for (n, o) in horses.enumerated() where n != i {
            taken.append(stem(o.hold, 0).at)
            if let next = o.next { taken.append(stem(next, 0).at) }
        }
        for apart in [Float(1.7), 0.6] {
            // (each place as likely as it is in sight and near; one is drawn by lot)
            var odds: [Float] = [], sum: Float = 0
            for h in holds {
                var w: Float = (0.5 + h.seen) * min(1, pow(2.6 / h.at.z, 3))
                if let here, simd_distance(SIMD2(here.x, here.z), SIMD2(h.at.x, h.at.z)) < apart { w = 0 }
                if w > 0, taken.contains(where: { simd_distance($0, h.at) < 0.30 }) { w = 0 }
                odds.append(w); sum += w
            }
            guard sum > 0 else { continue }
            var lot = rnd() * sum
            for (c, w) in odds.enumerated() where w > 0 {
                lot -= w
                if lot <= 0 { return c }
            }
            return odds.lastIndex { $0 > 0 }
        }
        return nil
    }

    private func along(_ w: Way, _ f: Float) -> SIMD3<Float> { w.a + (w.b - w.a) * f + SIMD3(0, w.arch * sin(.pi * f), 0) }
    /// A way from a to b through open water: arched no higher than it must be. Nothing if there is none under the surface.
    private func plan(from a: SIMD3<Float>, to b: SIMD3<Float>, size: Float, in shoal: SeabedShoal) -> Way? {
        for arch in [Float(0), 0.12, 0.25, 0.40, 0.60, 0.85, 1.15] {
            var w = Way(a: a, b: b, arch: arch, long: 0)
            var clear = true, last = a
            for k in 1...40 {
                let f = Float(k) / 40, q = along(w, f)
                w.long += simd_distance(q, last); last = q
                // (its middle, half its height up; the ends are beside the kelp, looked at when the holds were found)
                if f > 0.07, f < 0.93, !shoal.open(q + SIMD3(0, 0.5 * size, 0), clear: 0.11) || q.y + size > shoal.surface - 0.12 { clear = false; break }
            }
            if clear { return w }
        }
        return nil
    }

    func spawn(_ count: Int, seed: UInt64) {
        state = seed &* 0x2545F4914F6CDD1D &+ 4242
        horses = []; parted = []
        moves = 0; swum = 0; holding = 0; time = 0; tight = 9; stayed = 0; clear = 0
        for n in 0..<max(count, 0) {
            guard let c = choose(for: nil) else { break }
            // (the first has the colours it was drawn with; the others their own)
            let hand: Float = rnd() < 0.5 ? 1 : -1
            horses.append(Horse(p: holds[c].at, yaw: profile(holds[c].at, hand: hand), beat: between(0, 6.28), size: Float(ProcessInfo.processInfo.environment["FLOW_HORSE_SIZE"] ?? "") ?? between(0.20, 0.27), seed: n == 0 ? 0 : between(0.02, 0.99),
                                hold: holds[c].hold, left: between(3, 14) + Float(n) * between(4, 9), pace: between(0.085, 0.125), hand: hand))
        }
        settle()
    }
    func settle() { was = horses; was2 = horses }

    func step(_ dt: Float, in shoal: SeabedShoal) {
        was2 = was; was = horses
        guard seabedHorses > 0, !horses.isEmpty else { return }
        time += dt
        let t = SeabedHorses.shaderTime(shoal.clock)
        for i in horses.indices {
            var h = horses[i]
            h.left -= dt
            var hard: Float = 0.15
            switch h.state {
            case 0:
                holding += dt
                clear += dt * (holds.first { $0.hold == h.hold }?.seen ?? 0).squareRoot()
                if h.left <= 0 {
                    // off to another stand, if there is a way there
                    h.left = between(4, 9)
                    let from = seat(h.hold, yaw: h.yaw, size: h.size, hand: h.hand, t).p
                    if let c = choose(for: i) {
                        let to = seat(holds[c].hold, yaw: profile(holds[c].at, hand: h.hand), size: h.size, hand: h.hand, t).p
                        if let w = plan(from: from, to: to, size: h.size, in: shoal) {
                            h.next = holds[c].hold; h.way = w; h.gone = 0; h.p = from; h.state = 1; h.left = 1.8
                        } else { stayed += 1 }
                    } else { stayed += 1 }
                }
            case 1:
                h.held = max(h.left / 1.8, 0)
                hard = 0.7
                if h.left <= 0 { h.held = 0; h.state = 2; moves += 1 }
            case 2:
                guard let w = h.way, let next = h.next else { h.state = 0; h.held = 1; break }
                hard = 1
                let rest = w.long - h.gone
                let d = along(w, min(h.gone / w.long + 0.03, 1)) - along(w, min(h.gone / w.long, 0.97))
                let turn = turned(atan2(d.z, d.x) - h.yaw)
                h.yaw += min(max(turn, -1.4 * dt), 1.4 * dt)
                // (it turns to face its way before it sets off, and slows as it comes to the stipe)
                let want = abs(turn) > 0.6 ? 0.012 : h.pace * min(1, 0.25 + rest / 0.22)
                h.speed += min(max(want - h.speed, -0.10 * dt), 0.05 * dt)
                h.gone += h.speed * dt; swum += h.speed * dt
                h.p = along(w, min(h.gone / w.long, 1))
                h.lean += (0.32 * min(h.speed / h.pace, 1) - h.lean) * min(1, 2 * dt)
                tight = min(tight, shoal.gap(h.p + SIMD3(0, 0.5 * h.size, 0)).far)
                if rest < 0.004 { h.hold = next; h.next = nil; h.way = nil; h.state = 3; h.left = 3; h.speed = 0 }
            default:
                // (it comes round to stand side on to the eye, on the eye's side of the stipe, as its tail takes hold)
                h.held = 1 - max(h.left / 3, 0)
                h.yaw += min(max(turned(profile(stem(h.hold, t).at, hand: h.hand) - h.yaw), -1.6 * dt), 1.6 * dt)
                h.lean += (0 - h.lean) * min(1, 2 * dt)
                hard = 0.5
                if h.left <= 0 { h.held = 1; h.state = 0; h.left = between(30, 90) }
            }
            h.amp += (hard - h.amp) * min(1, 3 * dt)
            // (its back fin: some thirty-five beats a second in the sea; here as fast as a picture every thirtieth of a second can show)
            h.beat = (h.beat + dt * 2 * .pi * (5 + 4 * h.amp)).truncatingRemainder(dividingBy: 2 * .pi)
            horses[i] = h
        }
    }

    private static let logs = ProcessInfo.processInfo.environment["FLOW_HORSELOG"] != nil
    /// The sea horses as the shaders' SbRock, as they are between two steps (back: how many steps before the last,
    /// 0 ... 2) at the moment that is drawn: one that holds on is where its stipe is at that moment.
    func write(into out: inout [SIMD4<Float>], runs: inout [(model: Int, from: Int, count: Int)], model: Int, back: Float, time: Double) {
        let a = back <= 1 ? was : was2, b = back <= 1 ? horses : was, f = back <= 1 ? 1 - back : 2 - back
        guard !horses.isEmpty, a.count == horses.count, b.count == horses.count else { return }
        runs.append((model, out.count / 4, horses.count))
        parted = []
        let t = SeabedHorses.shaderTime(time)
        var log = "horses:"
        for i in horses.indices {
            let o = a[i], h = b[i]
            let yaw = o.yaw + turned(h.yaw - o.yaw) * f, lean = o.lean + (h.lean - o.lean) * f
            let held = eased(o.held + (h.held - o.held) * f), amp = o.amp + (h.amp - o.amp) * f
            var beat = h.beat - o.beat
            if beat < 0 { beat += 2 * .pi }
            let flat = SIMD3(cos(yaw), 0, sin(yaw))
            // free: upright, leaning into its way, rising and sinking a little
            var p = o.p + (h.p - o.p) * f + SIMD3(0, 0.006 * sin(t * 1.9 + h.seed * 40), 0)
            var up = simd_normalize(SIMD3<Float>(0, cos(lean), 0) + flat * sin(lean))
            var wide = 70
            if held > 0, kelp.indices.contains(h.hold.kelp) {
                let s = seat(h.hold, yaw: yaw, size: h.size, hand: h.hand, t)
                p += (s.p - p) * held
                up = simd_normalize(up + (s.up - up) * held)
                wide = s.wide
            }
            let ahead = simd_normalize(flat - up * simd_dot(flat, up)), side = simd_cross(ahead, up) * h.hand
            // (the kelp gives way before it the more, the more it holds on: swimming, it can pass behind a blade)
            parted.append(SIMD4(p + up * (0.52 * h.size), h.size * (0.45 + 0.55 * held)))
            if SeabedHorses.logs { let m = p + up * (0.5 * h.size); log += String(format: " (%.2f %.2f %.2f s%d h%.2f)", m.x, m.y, m.z, h.state, held) }
            out.append(SIMD4(p, h.size))
            out.append(SIMD4(ahead.x, up.x, side.x, o.beat + beat * f))
            // (as a reef fish's: its own number in tens, and after the point half how hard its fins flutter)
            out.append(SIMD4(ahead.y, up.y, side.y, (h.seed * 99).rounded(.down) * 10 + min(max(amp, 0), 1) * 0.49))
            // (how wide its tail winds, in thousandths of its height, and after the point how far it is wound)
            out.append(SIMD4(ahead.z, up.z, side.z, Float(wide) + min(max(held, 0), 1) * 0.99))
        }
        parted.sort { $0.z < $1.z }
        if SeabedHorses.logs { fputs(log + "\n", stderr) }
    }

    /// One sea horse to look at (FishCheck's row of specimens): in the water at p, swimming, or as if holding on
    /// (FLOW_HORSE_HELD: how far its tail is wound, 0 ... 1).
    func specimen(at p: SIMD3<Float>, yaw: Float, time: Double) {
        let env = ProcessInfo.processInfo.environment
        var h = Horse(p: p, yaw: yaw, beat: Float((time * 40).truncatingRemainder(dividingBy: 2 * .pi)), size: Float(env["FLOW_HORSE_SIZE"] ?? "") ?? 0.18,
                      seed: Float(env["FLOW_HORSE_SEED"] ?? "") ?? 0, hold: Hold(kelp: -1, stipe: 0, at: 0), left: 0, pace: 0.1)
        h.held = Float(env["FLOW_HORSE_HELD"] ?? "") ?? 0; h.amp = 1 - 0.8 * h.held; h.state = 2
        horses = [h]
        settle()
    }

    /// For --fishcheck: what they did.
    var report: String {
        guard !horses.isEmpty else { return "no sea horses (\(kelp.count) kelp, \(holds.count) places to hold on)" }
        return String(format: "%d sea horses (%d kelp, %d places to hold on, %d of them in full sight of the eye, %d in part): set off %d times, swam %.1f m in all; held on %.0f%% of the time, and were then %.0f%% in sight past the blades; nearest a rock or coral on the way %.3f m; stayed for want of a way %d times",
                      horses.count, kelp.count, holds.count, holds.filter { $0.seen > 0.9 }.count, holds.filter { $0.seen > 0.05 && $0.seen <= 0.9 }.count, moves, swum, 100 * holding / max(time * Float(horses.count), 0.001), 100 * clear / max(holding, 0.001), tight, stayed)
    }
}
