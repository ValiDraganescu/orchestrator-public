import Foundation
import simd

/// The crabs of the Sea Floor. They walk on the sand and on the rocks, mostly sideways as crabs do, a few steps and
/// a stop; they go to a plant or up onto a rock, and feed there for a while: one claw then the other picks at the
/// leaves or at what grows on the stone and carries it to the mouth.
/// A crab stands on what is on top at its place (SeabedScene.top: the highest rock there, or the sand), so it never
/// goes through a rock: it climbs it, tilted as the stone is, at its walking pace however steep, and comes down the
/// other side. Plants do not stop it: it walks through them. Corals and anemones it goes round.
/// Moved on with the fish (SeabedShoal.update), drawn after them from Assets/crab0.mesh (make_crab.py) by the fishes'
/// shaders: sbCrabMove walks the legs and feeds with the claws, sbReefPaint paints it.
final class SeabedCrabs {
    struct Crab {
        var p: SIMD3<Float>                    // where it stands: under the middle of its shell, on the ground
        var up = SIMD3<Float>(0, 1, 0)         // which way the ground under it faces
        var face: Float                        // the way its eyes look, and the way it walks (angles about the upright)
        var way: Float
        var speed: Float = 0
        var gait: Float = 0                    // where its legs are in their step
        var amp: Float = 0, feed: Float = 0    // how much it is walking, and feeding, 0 ... 1
        var size: Float, seed: Float, pace: Float
        var goal: SIMD2<Float>
        var food = 0                           // what is at its goal: 0 nothing, 1 a plant, 2 a rock's growth
        var state = 0                          // 0 walking, 1 standing a moment, 2 feeding
        var left: Float = 0                    // how long it stays in that state
        var nearest: Float = 9, since: Float = 0       // how near its goal it has come, and how long ago it last came nearer
    }
    var crabs: [Crab] = []
    private var was: [Crab] = [], was2: [Crab] = []
    /// How far a foot is carried in a step, in shell widths (the shader's sbCrabMove takes the same).
    static let stride: Float = 0.30

    // What is on top, on a grid of two centimetres, each square worked out the first time a crab comes near it.
    private static let x0: Float = -12, z0: Float = 0.5, cell: Float = 0.02, nx = 1200, nz = 700
    private var high: [Float] = []
    private var stone: [Bool] = []
    private var scene: SeabedScene?
    private var grid: [SIMD2<Int32>: [Int]] = [:]
    private var rocks: [(x: Float, z: Float, r: Float)] = []
    private var plants: [(x: Float, z: Float, r: Float)] = []
    private var corals: [(x: Float, z: Float, r: Float)] = []
    private var coralsNear: [SIMD2<Int32>: [Int]] = [:]
    private var state: UInt64 = 1
    // (for --fishcheck)
    var walked: Float = 0, fedPlant: Float = 0, fedRock: Float = 0, climbed: Float = 0, jump: Float = 0, coralGap: Float = 9, onStone: Float = 0, time: Float = 0, lost = 0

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

    /// What a crab can stand on, and what is in its way: taken anew when the scene changes.
    func survey(_ scene: SeabedScene) {
        self.scene = scene
        grid = scene.rockGrid()
        high = [Float](repeating: .nan, count: SeabedCrabs.nx * SeabedCrabs.nz)
        stone = [Bool](repeating: false, count: SeabedCrabs.nx * SeabedCrabs.nz)
        rocks = (scene.rocks ?? []).map { ($0[0], $0[1], $0[2]) }
        plants = seabedPlantData.map { ($0.data[0].x, $0.data[0].z, $0.data[0].w) }
        // (how much of a coral is in the way, of its size: a dome or a soft animal's body; a branching coral not at all,
        // a crab goes in under its branches as it does through a plant)
        let solid: [Float] = [0, 0.55, 0.45, 0, 0, 0.55, 0.50, 0.45, 0.40, 0.28]
        corals = seabedCoralData.compactMap { c in
            let share = solid.indices.contains(c.model) ? solid[c.model] : 0.5
            return share > 0 ? (c.data[0].x, c.data[0].z, share * c.data[0].w) : nil
        }
        if ProcessInfo.processInfo.environment["FLOW_CRABLOG"] != nil { fputs("crab survey: \(rocks.count) rocks, \(corals.count) of \(seabedCoralData.count) corals in the way, \(plants.count) plants\n", stderr) }
        coralsNear = [:]
        for (n, c) in corals.enumerated() {
            let reach = c.r + 0.25
            for cx in Int32(((c.x - reach) * 2).rounded(.down))...Int32(((c.x + reach) * 2).rounded(.down)) {
                for cz in Int32(((c.z - reach) * 2).rounded(.down))...Int32(((c.z + reach) * 2).rounded(.down)) { coralsNear[SIMD2(cx, cz), default: []].append(n) }
            }
        }
        crabs = []; was = []; was2 = []
    }

    private func corner(_ ix: Int, _ iz: Int) -> Float {
        let i = iz * SeabedCrabs.nx + ix
        if high[i].isNaN, let scene {
            let t = scene.top(SeabedCrabs.x0 + Float(ix) * SeabedCrabs.cell, SeabedCrabs.z0 + Float(iz) * SeabedCrabs.cell, grid)
            high[i] = t.y; stone[i] = t.rock
        }
        return high[i]
    }
    /// How high the ground is at (x, z): the sand, or the top of the rock that lies over it.
    func ground(_ x: Float, _ z: Float) -> Float {
        let fx = min(max((x - SeabedCrabs.x0) / SeabedCrabs.cell, 0), Float(SeabedCrabs.nx) - 1.001)
        let fz = min(max((z - SeabedCrabs.z0) / SeabedCrabs.cell, 0), Float(SeabedCrabs.nz) - 1.001)
        let ix = Int(fx), iz = Int(fz), tx = fx - Float(ix), tz = fz - Float(iz)
        let a = corner(ix, iz), b = corner(ix + 1, iz), c = corner(ix, iz + 1), d = corner(ix + 1, iz + 1)
        return (a + (b - a) * tx) * (1 - tz) + (c + (d - c) * tx) * tz
    }
    /// Whether that is a rock.
    func rocky(_ x: Float, _ z: Float) -> Bool {
        let ix = Int(min(max((x - SeabedCrabs.x0) / SeabedCrabs.cell, 0), Float(SeabedCrabs.nx) - 1.001).rounded())
        let iz = Int(min(max((z - SeabedCrabs.z0) / SeabedCrabs.cell, 0), Float(SeabedCrabs.nz) - 1.001).rounded())
        _ = corner(ix, iz)
        return stone[iz * SeabedCrabs.nx + ix]
    }
    /// Where the crabs keep: on the floor the eye looks out over, not right under it and not far off.
    private func within(_ x: Float, _ z: Float) -> Bool { z > 1.15 && z < 9 && abs(x) < 0.85 * z + 0.25 }
    /// How far (x, z) is outside the nearest coral (under nought: in it), for a crab so wide; and the way out of it.
    private func coral(_ x: Float, _ z: Float, _ wide: Float) -> (far: Float, out: SIMD2<Float>) {
        var best: Float = 9, way = SIMD2<Float>(0, 1)
        for n in coralsNear[SIMD2(Int32((x * 2).rounded(.down)), Int32((z * 2).rounded(.down)))] ?? [] {
            let c = corals[n], d = SIMD2(x - c.x, z - c.z), l = simd_length(d), far = l - c.r - wide
            if far < best { best = far; way = l > 1e-5 ? d / l : SIMD2(1, 0) }
        }
        return (best, way)
    }

    /// Whether the straight way from a to b is free of corals, for a crab so wide.
    private func clear(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ wide: Float) -> Bool {
        let n = max(Int(simd_distance(a, b) / 0.03), 1)
        for k in 1...n {
            let q = a + (b - a) * (Float(k) / Float(n))
            if coral(q.x, q.y, wide).far < -0.01 { return false }
        }
        return true
    }

    /// Something to make for: a plant to eat, a rock to climb and graze, or just another place.
    private func choose(_ c: inout Crab) {
        let at = SIMD2(c.p.x, c.p.z)
        c.nearest = 9; c.since = 0; c.food = 0
        let wish = rnd()
        let wide = 0.9 * c.size
        for n in 0..<60 {
            if wish < 0.38, n < 40, !plants.isEmpty {
                let p = plants[Int(rnd() * Float(plants.count)) % plants.count], mid = SIMD2(p.x, p.z), far = simd_distance(mid, at)
                guard far < 2.2, far > 0.15, within(p.x, p.z) else { continue }
                let to = mid + (at - mid) / far * min(0.30 * p.r, 0.12)            // (at its edge, on the side it comes from)
                guard coral(to.x, to.y, wide).far > 0.01, n > 20 || clear(at, to, wide) else { continue }
                c.goal = to; c.food = 1
                return
            }
            if wish < 0.92, n < 40, !rocks.isEmpty {
                let r = rocks[Int(rnd() * Float(rocks.count)) % rocks.count], mid = SIMD2(r.x, r.z)
                guard r.r > 0.10, simd_distance(mid, at) < 4, within(r.x, r.z) else { continue }
                let a = between(0, 2 * .pi), off = between(0, 0.55) * r.r, to = mid + SIMD2(cos(a), sin(a)) * off
                guard rocky(to.x, to.y), simd_distance(to, at) > 0.15, coral(to.x, to.y, wide).far > 0.01, n > 20 || clear(at, to, wide) else { continue }
                c.goal = to; c.food = 2
                return
            }
            let a = between(0, 2 * .pi), to = at + SIMD2(cos(a), sin(a)) * between(0.3, 1.6)
            guard within(to.x, to.y), clear(at, to, wide) else { continue }
            c.goal = to
            return
        }
        c.goal = at + SIMD2(between(-0.3, 0.3), between(-0.3, 0.3))
    }

    /// The crabs set down, each somewhere of its own (the same for the same scene).
    func spawn(seed: UInt64) {
        crabs = []
        guard seabedCrabs > 0, scene != nil else { was = []; was2 = []; return }
        state = seed &* 0x9E3779B97F4A7C15 &+ 0xC2AB
        for _ in 0..<seabedCrabs {
            let size = between(0.070, 0.115)
            var at = SIMD2<Float>(0, 3)
            for _ in 0..<200 {
                let z = 1.4 + 5.5 * pow(rnd(), 1.4), x = between(-1, 1) * (0.70 * z)
                guard coral(x, z, size).far > 0.05, !crabs.contains(where: { simd_distance(SIMD2($0.p.x, $0.p.z), SIMD2(x, z)) < (seabedCrabs > 16 ? 0.25 : 0.5) }) else { continue }
                at = SIMD2(x, z)
                break
            }
            let face = between(-.pi, .pi)
            var c = Crab(p: SIMD3(at.x, ground(at.x, at.y), at.y), face: face, way: face + .pi / 2, gait: between(0, 6.28), size: size, seed: rnd(), pace: between(0.045, 0.070) * (size / 0.09), goal: at)
            choose(&c)
            c.left = between(1.5, 5)
            crabs.append(c)
        }
        settle()
    }
    /// Nothing to draw between: they are where they are.
    func settle() { was = crabs; was2 = crabs }

    /// How a crab so wide, looking that way, stands at a place: how high, and which way the ground under its feet faces.
    private func stand(_ at: SIMD2<Float>, _ face: Float, _ size: Float) -> (y: Float, up: SIMD3<Float>) {
        let a = 0.60 * size, f = SIMD2(cos(face), sin(face)), s = SIMD2(-f.y, f.x)
        let hc = ground(at.x, at.y)
        let hf = ground(at.x + f.x * a, at.y + f.y * a), hb = ground(at.x - f.x * a, at.y - f.y * a)
        let hl = ground(at.x + s.x * a, at.y + s.y * a), hr = ground(at.x - s.x * a, at.y - s.y * a)
        let df = (hf - hb) / (2 * a), ds = (hl - hr) / (2 * a)
        return (0.4 * hc + 0.15 * (hf + hb + hl + hr), simd_normalize(SIMD3<Float>(-f.x * df - s.x * ds, 1, -f.y * df - s.y * ds)))
    }

    /// A thirtieth of a second of their lives.
    func step(_ dt: Float) {
        was2 = was; was = crabs
        guard was.count == crabs.count else { settle(); return }
        time += dt
        for i in crabs.indices {
            var c = crabs[i]
            let at = SIMD2(c.p.x, c.p.z)
            var to = c.goal - at
            let far = simd_length(to)
            switch c.state {
            case 2:                                         // feeding: it faces what it eats, and stays
                c.left -= dt
                c.feed = min(c.feed + 2.0 * dt, 1); c.amp = max(c.amp - 4 * dt, 0); c.speed = 0
                if c.food == 1 { fedPlant += dt } else { fedRock += dt }
                if c.left <= 0 { choose(&c); c.state = 0; c.left = between(1.5, 5) }
            case 1:                                         // standing a moment
                c.left -= dt
                c.feed = max(c.feed - 3 * dt, 0); c.amp = max(c.amp - 4 * dt, 0); c.speed = 0
                if c.left <= 0 { c.state = 0; c.left = between(1.5, 5) }
            default:
                c.feed = max(c.feed - 3 * dt, 0)
                if c.feed > 0.05 { break }                  // (its claws come down first)
                if far < 0.025 {
                    if c.food > 0 { c.state = 2; c.left = between(12, 30) } else { choose(&c); c.state = 1; c.left = between(0.8, 3) }
                    break
                }
                to /= far
                for (j, o) in crabs.enumerated() where j != i {             // out of each other's way
                    let d = at - SIMD2(o.p.x, o.p.z), l = simd_length(d), room = 1.6 * (c.size + o.size)
                    if l < room, l > 1e-4 { to += d / l * (1 - l / room) * 2.5 }
                }
                let near = coral(at.x, at.y, 0.9 * c.size)                  // round a coral: along its side, not into it
                if near.far < 0.10 {
                    let into = simd_dot(to, near.out)
                    if into < 0 { to -= near.out * into * (1 - near.far / 0.10) }
                    to += near.out * 0.6 * (1 - near.far / 0.10)
                }
                let want = atan2(to.y, to.x)
                c.way += min(max(turned(want - c.way), -3.5 * dt), 3.5 * dt)
                // sideways, whichever side is nearer; but the last steps up to its food head first
                let ahead = c.food > 0 && far < 0.10
                let side = ahead ? c.way : (abs(turned(c.way + .pi / 2 - c.face)) < abs(turned(c.way - .pi / 2 - c.face)) ? c.way + .pi / 2 : c.way - .pi / 2)
                c.face += min(max(turned(side - c.face), -2.2 * dt), 2.2 * dt)
                c.speed += min(max(c.pace * (far < 0.08 ? 0.5 : 1) - c.speed, -0.4 * dt), 0.25 * dt)
                c.amp = min(c.amp + 4 * dt, 1)
                // along the ground: up a steep rock it gets on no faster than it walks
                let d = SIMD2(cos(c.way), sin(c.way)), e: Float = 0.03
                let rise = (ground(at.x + d.x * e, at.y + d.y * e) - ground(at.x - d.x * e, at.y - d.y * e)) / (2 * e)
                let step = c.speed * dt
                var next = at + d * (step / (1 + rise * rise).squareRoot())
                let hit = coral(next.x, next.y, 0.9 * c.size)
                if hit.far < 0 { next -= hit.out * hit.far }
                // (where the stone rises faster than that slope told: only as far as it can climb in the time)
                let lift = abs(stand(next, c.face, c.size).y - c.p.y)
                if lift > 1.2 * step { next = at + (next - at) * (1.2 * step / lift) }
                if !within(next.x, next.y) { next = at; choose(&c) }
                c.p.x = next.x; c.p.z = next.y
                c.gait = (c.gait + .pi * step / (SeabedCrabs.stride * c.size)).truncatingRemainder(dividingBy: 2 * .pi)
                walked += step
                coralGap = min(coralGap, coral(next.x, next.y, 0).far)
                // (a goal it cannot get nearer to: another)
                if far < c.nearest - 0.02 { c.nearest = far; c.since = 0 } else { c.since += dt }
                if c.since > 6 { choose(&c); lost += 1 }
                c.left -= dt
                if c.left <= 0 { c.state = 1; c.left = between(0.4, 2.2) }
            }
            if c.state == 2 || (c.state == 1 && c.food > 0 && far < 0.2) {              // turning to its food
                if far > 1e-3 { c.face += min(max(turned(atan2(to.y, to.x) - c.face), -1.5 * dt), 1.5 * dt) }
            }
            // It stands on the ground under its feet, tilted as that lies.
            let (y, n) = stand(SIMD2(c.p.x, c.p.z), c.face, c.size)
            c.up = simd_normalize(c.up + (n - c.up) * min(dt * 7, 1))
            let before = c.p.y
            c.p.y += min(max((y - c.p.y) * min(dt * 14, 1), -0.14 * dt), 0.14 * dt)
            jump = max(jump, abs(c.p.y - before) / dt)
            if let scene { climbed = max(climbed, c.p.y - scene.floor(c.p.x, c.p.z)) }
            if rocky(c.p.x, c.p.z) { onStone += dt }
            crabs[i] = c
        }
    }

    private static let logs = ProcessInfo.processInfo.environment["FLOW_CRABLOG"] != nil
    /// The crabs as the shaders' SbRock, as they are between two steps (back: how many steps before the last, 0 ... 2).
    func write(into out: inout [SIMD4<Float>], runs: inout [(model: Int, from: Int, count: Int)], model: Int, back: Float) {
        let a = back <= 1 ? was : was2, b = back <= 1 ? crabs : was, t = back <= 1 ? 1 - back : 2 - back
        guard !crabs.isEmpty, a.count == crabs.count, b.count == crabs.count else { return }
        runs.append((model, out.count / 4, crabs.count))
        if SeabedCrabs.logs { fputs("crabs: " + crabs.map { String(format: "(%.2f %.2f %.2f s%d f%d %@)", $0.p.x, $0.p.y, $0.p.z, $0.state, $0.food, rocky($0.p.x, $0.p.z) ? "rock" : "sand") }.joined(separator: " ") + "\n", stderr) }
        for i in crabs.indices {
            let o = a[i], c = b[i]
            let p = o.p + (c.p - o.p) * t, up = simd_normalize(o.up + (c.up - o.up) * t)
            let face = o.face + turned(c.face - o.face) * t, way = o.way + turned(c.way - o.way) * t
            var gait = c.gait - o.gait
            if gait < 0 { gait += 2 * .pi }
            let flat = SIMD3(cos(face), 0, sin(face))
            let ahead = simd_normalize(flat - up * simd_dot(flat, up)), side = simd_cross(ahead, up)
            let amp = o.amp + (c.amp - o.amp) * t, feed = o.feed + (c.feed - o.feed) * t
            out.append(SIMD4(p, c.size))
            out.append(SIMD4(ahead.x, up.x, side.x, o.gait + gait * t))
            // (as a reef fish's: its own number in tens, how much it feeds in ones, and after the point half how much it walks)
            out.append(SIMD4(ahead.y, up.y, side.y, (c.seed * 99).rounded(.down) * 10 + (min(max(feed, 0), 1) * 9).rounded() + min(max(amp, 0), 1) * 0.49))
            out.append(SIMD4(ahead.z, up.z, side.z, turned(way - face)))
        }
    }

    /// One crab to look at (FishCheck's row of specimens): standing in the water at p, walking or feeding.
    func specimen(at p: SIMD3<Float>, yaw: Float, time: Double) {
        let env = ProcessInfo.processInfo.environment
        var c = Crab(p: p, face: yaw, way: yaw + .pi / 2, size: Float(env["FLOW_CRAB_SIZE"] ?? "") ?? 0.07, seed: 0.37, pace: 0.06, goal: .zero)
        c.feed = Float(env["FLOW_CRAB_FEED"] ?? "") ?? 0
        c.amp = 1 - c.feed
        c.gait = Float((time * 5).truncatingRemainder(dividingBy: 2 * .pi))
        if let tilt = Float(env["FLOW_CRAB_TILT"] ?? "") { c.up = simd_normalize(SIMD3(0, cos(tilt * .pi / 180), -sin(tilt * .pi / 180))) }
        crabs = [c]
        settle()
    }

    /// For --fishcheck: what they did.
    var report: String {
        guard !crabs.isEmpty else { return "no crabs" }
        return String(format: "%d crabs: walked %.1f m each on average; fed at plants %.0f s, on rocks %.0f s in all; %.0f%% of their time on a rock; highest over the sand %.2f m; fastest up or down %.2f m/s; nearest a coral's middle ring %.3f m; gave a goal up %d times",
                      crabs.count, walked / Float(crabs.count), fedPlant, fedRock, 100 * onStone / max(time * Float(crabs.count), 0.001), climbed, jump, coralGap, lost)
    }
}
