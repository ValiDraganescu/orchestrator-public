import Foundation
import simd

/// The fish of the Sea Floor: neon tetras in shoals, and among them a few reef fish, each kind in its own small
/// group (`Reef`): blue tangs, yellow tangs, powder blue tangs, angelfish and butterflyfish, and pairs of
/// clownfish that keep to an anemone.
/// The reef fish swim as their families do in the sea (Fulton 2007, "Swimming speed performance in coral reef fishes";
/// Fulton et al. 2005; Cannas et al. 2006 on the surfperch; Korsmeyer et al. 2002): tangs and clownfish with their
/// breast fins alone, both beating together, the body stiff and the tail only a rudder; butterflyfish and angelfish
/// with tail and breast fins together. The fins beat 0.81 + 0.76 x speed (in lengths a second) times a second, faster
/// in a smaller fish; they cruise at a length or two a second. Yellow and powder blue tangs graze the rocks, some
/// forty bites a minute, each a nod of the head (Tebbett et al. 2023; Mihalitsis et al. 2024); butterflyfish and
/// angelfish pick at them more seldom; blue tangs feed on plankton a metre or so over the bottom; clownfish keep to
/// their anemone.
/// No fish turns like a board. Its head swings to the new heading first; its body behind the shoulders follows a
/// moment later, the tail last (`bend`: how far the tail's heading is still behind the head's, in radians; the
/// shader curves the body by it from three tenths of the way back, sbFishVertex). A tetra, kicking, bends into a C
/// and straightens as it glides; a deep reef fish bends less, and more slowly.
/// A neon tetra's rules first.
/// A tetra does not swim steadily. It kicks: a few beats of its tail, then it glides with its body straight and its
/// tail still, losing speed, until it kicks again, about twice a second; and it turns as it kicks, not as it glides
/// (measured on the rummy-nose tetra: Calovi et al. 2018, "Disentangling and modeling interactions in fish with
/// burst-and-coast swimming": 0.5 s between kicks, the glide's speed dying away over 0.8 s, each kick's heading off
/// by 20 degrees or so of its own accord, less near a wall). Each steers by the few fish nearest it (it keeps clear of them,
/// swims the way they swim, and stays with them), by where its shoal is heading, and by what is in its way: every
/// rock and coral as its own shape (SolidShapes), the sand and the plants on it as a field of heights it stays
/// above, the kelp it goes round, the surface, and the edges of what the eye takes in.
/// A fish is a body with a nose: it only ever swims the way it points, and turns no faster than a fish can, its turn
/// building up and dying away. So it comes about in an arc, and never jumps sideways.
/// A shoal idles in one place for a while, the fish hanging in the water, then moves off to another: near the eye
/// or far, high or low.
/// One shoal for both screens: whichever draws first moves it on.
final class SeabedShoal {
    static let shared = SeabedShoal()
    /// A grown neon tetra, nose to tail tips (m).
    static let length: Float = 0.042

    struct Fish {
        var p: SIMD3<Float>
        var yaw: Float, pitch: Float, yawing: Float, pitching: Float, speed: Float
        var stray: Float                                   // which way its own mind is pulling it just now (an angle)
        var beat: Float, seed: Float, bend: Float, amp: Float, size: Float
        var school: Int
        /// A tetra swims in kicks: so long till its next, so long left of this one's burst, the speed the burst brings it
        /// to, and how far it has yet to turn in it.
        /// (A reef fish that grazes: `kick` till its next bite, `burst` what is left of this one.)
        var kick: Float = 0, burst: Float = 0, peak: Float = 0.04, aim: Float = 0
        var row: Float = 0.3                               // how wide a reef fish's breast fins beat, 0 ... 1
        /// Fishing (see `Line`): which line it is going for or is on, and how far that has gone: 0 free, 1 going for
        /// the bait, 2 nibbling, 3 hooked, 4 out of the water.
        var hook = -1, caught = 0
        var kind = 0                                       // 0 a neon tetra; 1 ... a reef fish (Reef.all[kind - 1])
        var long: Float { SeabedShoal.length * size }
        /// A reef fish is deep and long: it keeps this much farther off everything than a tetra does.
        var room: Float { kind == 0 ? 0 : 0.22 * long }
        var ahead: SIMD3<Float> { SIMD3(cos(yaw) * cos(pitch), sin(pitch), sin(yaw) * cos(pitch)) }
    }
    struct School { var at: SIMD3<Float>, to: SIMD3<Float>; var rest: Float, pace: Float, wide: Float, since: Float; var kind = 0; var home: SIMD3<Float>? = nil; var body: Float = 0 }
    /// The reef fish: how long each kind grows (m), how many swim together, and how many such groups there are
    /// among 240 tetras. Their models are Assets/make_reef.py's, in this order; their colours sbReefPaint's.
    struct Reef { let name: String, long: Float, together: Int, groups: Float }
    static let reef = [Reef(name: "blue tang", long: 0.17, together: 4, groups: 1), Reef(name: "clownfish", long: 0.075, together: 2, groups: 2),
                       Reef(name: "yellow tang", long: 0.14, together: 5, groups: 1), Reef(name: "powder blue tang", long: 0.16, together: 2, groups: 1),
                       Reef(name: "regal angelfish", long: 0.17, together: 2, groups: 1), Reef(name: "bicolor angelfish", long: 0.10, together: 2, groups: 1),
                       Reef(name: "raccoon butterflyfish", long: 0.13, together: 2, groups: 1)]
    /// A fishing line let down from the surface: a bobber, the line under it, a shot, a hook with a worm on it. A reef
    /// fish comes for the worm now and then; it nibbles (the bobber twitches); it leaves, or it is hooked: it fights
    /// for a moment, is hauled up through the surface, and is gone. Then the line is cast again, with a new worm, and
    /// a fish of that kind swims in from beside what the eye sees.
    /// state: 0 waiting, 1 a fish coming, 2 nibbling, 3 the fish hooked and fighting, 4 hauled up, 5 out, 6 cast and sinking.
    struct Line {
        var x: Float, z: Float, deep: Float                // where; how far under the surface the hook hangs
        var state = 0, fish = -1
        var t: Float = 0, wait: Float                      // how long in this state; how long it waits in it
        var takes = true, worm = true
        var mouth = SIMD3<Float>.zero, from = SIMD3<Float>.zero, yaw: Float = 0       // the hooked fish's mouth; where and how it was hooked
        var bobber = SIMD3<Float>.zero, end = SIMD3<Float>.zero                       // as drawn: the bobber, the hook's eye
        static let hook: Float = 0.045, bobber: Float = 0.060, worm: Float = 0.09     // how long the hook, how wide the bobber, how long the worm (m)
    }
    private var lines: [Line] = []
    private var catches = 0, nibbles = 0
    /// The models of the tackle, after the fish's (Renderer): bobber, line, hook, worm.
    static let tackle = 4
    /// Which fish are reef fish (they are few: each looks at all the others).
    private var big: [Int] = []
    private var asked = -1
    /// Each run of fish drawn from one model, in the order they are drawn: 0 the tetra, 1 the finer tetra, 2 ... the reef fish.
    private var runs: [(model: Int, from: Int, count: Int)] = []

    private var fish: [Fish] = []
    private var schools: [School] = []
    /// How high the sand and the plants on it reach, on a grid over the scene.
    private var ground: [Float] = []
    private var kelp: [SIMD3<Float>] = []          // x, z, how far to keep off
    /// The rocks and corals, and which of them (and of the kelp) reach over each quarter-metre square of the floor
    /// (x from -18 to 18, z from -2 to 20): one flat list, each square's part of it from `from[c]` to `from[c + 1]`.
    private struct Solid { var mid, a0, a1, a2: SIMD3<Float>; var reach: Float, size: Float; var table: Int }
    private var solids: [Solid] = []
    private var tables: [Float] = []               // every shape's table of how far it reaches (SolidShapes), end to end
    private var solidFrom: [Int32] = [], solidList: [Int32] = [], kelpFrom: [Int32] = [], kelpList: [Int32] = []
    private var roof: [Float] = []                 // above this, nothing in the square is within reach
    private var anemones: [SIMD3<Float>] = []
    /// How far off a rock or coral is still felt.
    private static let sense: Float = 0.30
    private static let squaresX = 144, squaresZ = 88
    private static func square(_ x: Float, _ z: Float) -> Int {
        let cx = Int(((x + 18) * 4).rounded(.down)), cz = Int(((z + 2) * 4).rounded(.down))
        return cx >= 0 && cz >= 0 && cx < squaresX && cz < squaresZ ? cz * squaresX + cx : -1
    }
    /// The fish one and two steps ago: what is drawn is between two steps, wherever the frame's moment falls.
    private var was: [Fish] = [], was2: [Fish] = []
    private var heading: [SIMD3<Float>] = [], moving: [SIMD3<Float>] = []
    private var shown: Double?
    private var surface: Float = 2
    private var eye: Float = 0.5
    private var groundOf: Int?
    private var state: UInt64 = 1
    /// The fish as the shaders' SbRock, the farthest first; and how many of the last are close to the eye.
    private var places: [SIMD4<Float>] = []
    private var between: [Fish] = [], order: [Int] = []
    private var clock: Double = 0                  // the moment `fish` is at
    private static let tick = 1.0 / 30
    private let lock = NSLock()

    static let x0: Float = -16, cell: Float = 0.125, nx = 256, nz = 144

    private func rnd() -> Float {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24)
    }
    private func between(_ a: Float, _ b: Float) -> Float { a + (b - a) * rnd() }

    /// How high the sand, or the plant on it, reaches under (x, z).
    private func height(_ x: Float, _ z: Float) -> Float {
        let fx = min(max((x - SeabedShoal.x0) / SeabedShoal.cell, 0), Float(SeabedShoal.nx) - 1.001)
        let fz = min(max(z / SeabedShoal.cell, 0), Float(SeabedShoal.nz) - 1.001)
        let ix = Int(fx), iz = Int(fz), tx = fx - Float(ix), tz = fz - Float(iz), i = iz * SeabedShoal.nx + ix
        let a = ground[i] + (ground[i + 1] - ground[i]) * tx, b = ground[i + SeabedShoal.nx] + (ground[i + SeabedShoal.nx + 1] - ground[i + SeabedShoal.nx]) * tx
        return a + (b - a) * tz
    }

    /// What there is to keep clear of: the rocks and corals as they stand, the sand, and each plant as the rounded
    /// space its leaves fill.
    private func survey(_ scene: SeabedScene) {
        let nx = SeabedShoal.nx, nz = SeabedShoal.nz, cell = SeabedShoal.cell, x0 = SeabedShoal.x0
        var g = [Float](repeating: 0, count: nx * nz)
        for iz in 0..<nz { for ix in 0..<nx { g[iz * nx + ix] = scene.floor(x0 + Float(ix) * cell, Float(iz) * cell) } }
        kelp = []
        for p in seabedPlantData {
            let at = p.data[0], tall = p.data[3].w * at.w * 1.05, wide = at.w * 1.05
            if p.model == 7 { kelp.append(SIMD3(at.x, at.z, 0.85 * at.w)); continue }
            let ax = max(Int(((at.x - wide - x0) / cell).rounded(.down)), 0), bx = min(Int(((at.x + wide - x0) / cell).rounded(.up)), nx - 1)
            let az = max(Int(((at.z - wide) / cell).rounded(.down)), 0), bz = min(Int(((at.z + wide) / cell).rounded(.up)), nz - 1)
            guard ax <= bx, az <= bz else { continue }
            for iz in az...bz { for ix in ax...bx {
                let dx = (x0 + Float(ix) * cell - at.x) / wide, dz = (Float(iz) * cell - at.z) / wide, off = dx * dx + dz * dz
                guard off < 1 else { continue }
                g[iz * nx + ix] = max(g[iz * nx + ix], at.y + tall * (0.5 + 0.5 * (1 - off).squareRoot()))
            } }
        }
        // (and a little to every side of each)
        var wide = g
        for iz in 1..<(nz - 1) { for ix in 1..<(nx - 1) {
            var m = g[iz * nx + ix]
            for dz in -1...1 { for dx in -1...1 { m = max(m, g[(iz + dz) * nx + ix + dx]) } }
            wide[iz * nx + ix] = m
        } }
        ground = wide
        let per = SolidShapes.wide * SolidShapes.high
        tables = SolidShapes.all.flatMap { $0.far }
        solids = Seabed.hulls(of: scene, corals: seabedCoralData).filter { $0.shape >= 0 && ($0.shape + 1) * per <= tables.count }.map {
            Solid(mid: $0.mid, a0: $0.axes[0], a1: $0.axes[1], a2: $0.axes[2], reach: $0.half.x + SeabedShoal.sense, size: $0.size, table: $0.shape * per)
        }
        let sx = SeabedShoal.squaresX, sz = SeabedShoal.squaresZ
        func lists(_ things: [(x: Float, z: Float, r: Float)]) -> (from: [Int32], list: [Int32]) {
            var near = [[Int32]](repeating: [], count: sx * sz)
            for (n, t) in things.enumerated() {
                let ax = max(Int(((t.x - t.r + 18) * 4).rounded(.down)), 0), bx = min(Int(((t.x + t.r + 18) * 4).rounded(.down)), sx - 1)
                let az = max(Int(((t.z - t.r + 2) * 4).rounded(.down)), 0), bz = min(Int(((t.z + t.r + 2) * 4).rounded(.down)), sz - 1)
                guard ax <= bx, az <= bz else { continue }
                for cz in az...bz { for cx in ax...bx { near[cz * sx + cx].append(Int32(n)) } }
            }
            var from: [Int32] = [0]
            from.reserveCapacity(sx * sz + 1)
            for l in near { from.append(from.last! + Int32(l.count)) }
            return (from, near.flatMap { $0 })
        }
        (solidFrom, solidList) = lists(solids.map { ($0.mid.x, $0.mid.z, $0.reach) })
        (kelpFrom, kelpList) = lists(kelp.map { ($0.x, $0.y, $0.z + 0.10 + 0.25) })
        anemones = seabedCoralData.filter { $0.model == SeabedScene.softFrom }.map { SIMD3($0.data[0].x, $0.data[0].y, $0.data[0].z) }
        roof = (0..<(sx * sz)).map { c in (Int(solidFrom[c])..<Int(solidFrom[c + 1])).reduce(-Float.infinity) { max($0, solids[Int(solidList[$1])].mid.y + solids[Int(solidList[$1])].reach) } }
        surface = scene.waterDepth
        eye = scene.eyeHeight
        place()
    }

    /// Where the lines hang: in the open water in the top quarter of the widest screen's picture, in its middle half.
    /// That screen sees little upwards (sbTan): the surface only from some ten metres off. So the first line is that
    /// far, its bobber in sight; the others nearer, six to eight metres off, where a fish on the hook is large: their
    /// lines come down from above the picture. Nothing within reach of a line or of a fish on it, all the way down;
    /// no kelp before it; the hook where the eye sees it.
    private func place() {
        lines = []
        guard seabedFishing else { return }
        var s: UInt64 = 0x51ED270B
        func r() -> Float { s = s &* 6364136223846793005 &+ 1442695040888963407; return Float(s >> 40) / Float(1 << 24) }
        for n in 0..<20000 where lines.count < 3 {
            let farFrom = (surface - eye + 0.12) / 0.17 + 0.2
            let far = lines.isEmpty && n < 6000 && farFrom < 15.5
            let z = far ? farFrom + 1.2 * r() : 4.4 + 2.2 * r(), x = (r() * 2 - 1) * 0.34 * z
            // (the picture's top is 0.17 of the distance over the eye, the foot of its top quarter 0.04)
            let deep = far ? 0.50 + 0.35 * r() : surface - eye - (0.065 + 0.065 * r()) * z
            guard deep >= 0.45, !lines.contains(where: { abs($0.x / $0.z - x / z) < 0.09 }) else { continue }
            var free = true
            var y = surface - deep - 0.45
            while y < surface, free {
                for (dx, dz) in [(Float(0), Float(0)), (0.3, 0), (-0.3, 0), (0, 0.3), (0, -0.3)] {
                    let q = SIMD3(x + dx, y, z + dz)
                    if gap(q).far < 0.25 || y - height(q.x, q.z) < 0.25 { free = false }
                }
                y += 0.12
            }
            // (in sight, hook and line; and for the first tries, open water behind the hook, not leaves)
            let hook = SIMD3(x, surface - deep - 0.1, z), from = SIMD3<Float>(0, eye, 0)
            guard free, seen(hook), seen(SIMD3(x, min(surface - 0.5 * deep, eye + 0.16 * z), z)) else { continue }
            if n < 12000, !far, !seen(from + (hook - from) * ((z + 5) / z)) { continue }
            // (no kelp near it, nor between it and the eye)
            let to = SIMD2(x, z), l2 = simd_length_squared(to)
            guard !kelp.contains(where: { k in
                let at = SIMD2(k.x, k.y), t = min(max(simd_dot(at, to) / l2, 0), 1)
                return simd_distance(at, to) < k.z + 0.75 || simd_distance(at, to * t) < k.z + 0.22
            }) else { continue }
            lines.append(Line(x: x, z: z, deep: deep, wait: 6 + 14 * Float(lines.count) + 8 * r()))
        }
    }

    /// A place out of the eye's sight, to one side, in open water: where a fish comes back in.
    private func aside(body: Float, near: SIMD3<Float>) -> SIMD3<Float> {
        for _ in 0..<200 {
            let z = min(max(near.z + between(-1.5, 1.5), 2.2), 8), x = (rnd() < 0.5 ? -1 : 1) * (0.90 * z + 0.30)
            let q = SIMD3(x, height(x, z) + body + between(0.3, 1.0), z)
            if open(q, clear: 0.10 + body) { return q }
        }
        return somewhere(body: body)
    }

    /// Moves the lines on, and the fish that are on them.
    private func angle(_ dt: Float) {
        for k in lines.indices {
            var l = lines[k]
            l.t += dt
            let hang = SIMD3(l.x, surface - l.deep, l.z)                     // the hook's eye as it hangs
            let bait = hang - SIMD3(0, Line.hook + 0.03, 0)                  // the worm, where a fish takes it
            l.bobber = SIMD3(l.x, surface - 0.006 + 0.004 * sin(1.9 * Float(clock) + Float(k) * 2.1), l.z)
            l.end = hang
            switch l.state {
            case 0:
                if l.t > l.wait {
                    // the nearest reef fish that is free, and not a clownfish (they do not leave their anemone)
                    var best = -1, least: Float = l.z > 10 ? 11 : 6
                    for i in big where fish[i].caught == 0 && fish[i].kind != 2 {
                        let far = simd_distance(fish[i].p, bait)
                        if far < least { least = far; best = i }
                    }
                    if best >= 0 { fish[best].caught = 1; fish[best].hook = k; l.fish = best; l.state = 1; l.t = 0; l.takes = rnd() < 0.7 }
                    else { l.wait += 3 }
                }
            case 1:
                let f = fish[l.fish], nose = f.p + f.ahead * (0.5 * f.long)
                if simd_distance(nose, bait) < 0.035 { l.state = 2; l.t = 0; fish[l.fish].caught = 2; nibbles += 1 }
                else if l.t > (l.z > 10 ? 75 : 30) { fish[l.fish].caught = 0; fish[l.fish].hook = -1; l.fish = -1; l.state = 0; l.t = 0; l.wait = between(5, 12) }
            case 2:
                // it mouths the worm: still but for its fins, nodding at it; the bobber twitches
                var f = fish[l.fish]
                f.speed = 0.004; f.yawing *= 0.8; f.pitching = 0
                f.pitch += (0.10 * sin(l.t * 9) - f.pitch) * min(1, 6 * dt)
                f.p += (bait - f.ahead * (0.5 * f.long) - f.p) * min(1, 3 * dt)
                f.beat = (f.beat + dt * 2 * .pi * 1.6).truncatingRemainder(dividingBy: 2 * .pi)
                f.row += (0.5 - f.row) * min(1, 4 * dt); f.amp += (0.1 - f.amp) * min(1, 4 * dt); f.bend *= 0.9
                l.bobber.y -= 0.014 * abs(sin(l.t * 8.5)) * (0.5 + 0.5 * sin(l.t * 2.3 + 1))
                if l.t > 1.7 {
                    if l.takes {
                        f.caught = 3; l.state = 3; l.t = 0; l.worm = false
                        l.from = f.p + f.ahead * (0.5 * f.long); l.mouth = l.from; l.yaw = f.yaw
                    } else {
                        f.caught = 0; f.hook = -1; l.fish = -1; l.state = 0; l.t = 0; l.wait = between(8, 20)
                    }
                }
                fish[l.fish >= 0 ? l.fish : lines[k].fish] = f
            case 3:
                // hooked: it turns to run, and is brought up short; it thrashes, and the bobber is dragged under
                var f = fish[l.fish]
                let u = min(l.t / 1.1, 1), away = SIMD3(-cos(l.yaw), 0, -sin(l.yaw))
                f.yaw = turned(l.yaw + 2.2 * u * u * (3 - 2 * u) * (f.seed < 0.5 ? 1 : -1) + 0.45 * sin(l.t * 2 * .pi * 2.6))
                f.pitch += (-0.25 - f.pitch) * min(1, 5 * dt)
                l.mouth = l.from + away * (0.10 * sin(0.5 * .pi * u)) - SIMD3(0, 0.07 * sin(.pi * u), 0)
                f.p = l.mouth - f.ahead * (0.5 * f.long)
                f.bend = 0.42 * sin(l.t * 2 * .pi * 3.6); f.amp = 1.6; f.row = 1; f.speed = 0.1
                f.beat = (f.beat + dt * 2 * .pi * 4).truncatingRemainder(dividingBy: 2 * .pi)
                l.end = l.mouth
                l.bobber = SIMD3(l.x + 0.5 * (l.mouth.x - l.x), surface - 0.10 * min(l.t / 0.25, 1), l.z + 0.5 * (l.mouth.z - l.z))
                if l.t > 1.1 { l.state = 4; l.t = 0; l.from = l.mouth }
                fish[l.fish] = f
            case 4:
                // hauled up: hanging from the line by its mouth, nose up, still thrashing, faster and faster
                var f = fish[l.fish]
                let rise = min(0.15 + 0.9 * l.t, 0.8)
                l.mouth.y += rise * dt
                l.mouth.x += (l.x - l.mouth.x) * min(1, 3 * dt); l.mouth.z += (l.z - l.mouth.z) * min(1, 3 * dt)
                f.pitch += (1.30 - f.pitch) * min(1, 4.5 * dt)
                f.yaw = turned(f.yaw + 1.6 * sin(l.t * 2 * .pi * 2.2) * dt)
                f.p = l.mouth - f.ahead * (0.5 * f.long)
                f.bend = 0.40 * sin(l.t * 2 * .pi * 3.2 + 1); f.amp = 1.5; f.row = 1; f.speed = rise
                f.beat = (f.beat + dt * 2 * .pi * 4).truncatingRemainder(dividingBy: 2 * .pi)
                l.end = l.mouth
                l.bobber = SIMD3(l.x, surface - 0.10 + 1.15 * (l.mouth.y - l.from.y), l.z)
                if l.mouth.y - 1.05 * f.long > surface {
                    f.caught = 4; f.p.y = surface + 6; l.state = 5; l.t = 0; l.wait = between(6, 11); catches += 1
                }
                fish[l.fish] = f
            case 5:
                if l.t > l.wait {
                    // cast again; and a fish of that kind comes back to its own, from out of sight
                    var f = fish[l.fish]
                    f.p = aside(body: 0.55 * f.long, near: schools[f.school].at)
                    f.caught = 0; f.hook = -1; f.pitch = 0; f.bend = 0; f.amp = 0.3; f.speed = 0.05; f.yawing = 0; f.pitching = 0
                    f.yaw = atan2(schools[f.school].at.z - f.p.z, schools[f.school].at.x - f.p.x)
                    fish[l.fish] = f
                    l.fish = -1; l.state = 6; l.t = 0; l.worm = true
                }
            default:
                // the bobber lands and rocks; the hook sinks to where it hangs
                let u = min(l.t / 2.6, 1)
                l.end = SIMD3(l.x, surface - 0.03 - (l.deep - 0.03) * (1 - (1 - u) * (1 - u)), l.z)
                l.bobber.y = surface - 0.006 - 0.03 * exp(-2.2 * l.t) * cos(l.t * 9)
                if u >= 1 { l.state = 0; l.t = 0; l.wait = between(16, 38) }
            }
            lines[k] = l
        }
    }
    /// The tackle as the shaders' SbRock, after the fish in `out`, and its runs.
    private func rig(into out: inout [SIMD4<Float>]) {
        let base = 2 + SeabedShoal.reef.count
        func put(_ at: SIMD3<Float>, _ size: Float, _ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>, beat: Float = 0) {
            out.append(SIMD4(at, size)); out.append(SIMD4(x.x, y.x, z.x, beat)); out.append(SIMD4(x.y, y.y, z.y, 0)); out.append(SIMD4(x.z, y.z, z.z, 0))
        }
        let shown = lines.filter { $0.state != 5 }
        if ProcessInfo.processInfo.environment["FLOW_LINELOG"] != nil { fputs("rig: \(lines.count) lines, \(shown.count) shown, surface \(surface), \(shown.map { "\($0.bobber) \($0.end) state \($0.state)" })\n", stderr) }
        guard !shown.isEmpty else { return }
        let X = SIMD3<Float>(1, 0, 0), Y = SIMD3<Float>(0, 1, 0), Z = SIMD3<Float>(0, 0, 1)
        runs.append((base, out.count / 4, shown.count))
        for l in shown { put(l.bobber, Line.bobber, X, Y, Z) }
        runs.append((base + 1, out.count / 4, shown.count))
        for l in shown {            // from the hook's eye up to the bobber's peg; as thick as the eye can just make out
            let top = l.bobber - SIMD3(0, 0.8 * Line.bobber, 0), along = top - l.end
            var a = simd_cross(along, Z); a = simd_length(a) > 1e-5 ? simd_normalize(a) : X
            let b = simd_normalize(simd_cross(a, along))
            let thick = max(0.0010, 0.00024 * l.z)
            put(l.end, 1, a * thick, along, b * thick)
        }
        runs.append((base + 2, out.count / 4, shown.count))
        for l in shown { put(l.end, Line.hook, X, Y, Z) }
        let wormy = shown.filter { $0.worm }
        if !wormy.isEmpty {
            runs.append((base + 3, out.count / 4, wormy.count))
            // (on the hook's bend, hanging: its length along what the model calls x)
            for l in wormy { put(l.end + SIMD3(0.008, -0.78 * Line.hook, 0), Line.worm, SIMD3(0.12, -0.99, 0), SIMD3(0.99, 0.12, 0), Z, beat: Float(clock) * 4.5 + l.x * 7) }
        }
    }

    /// How far `p` is from the nearest rock or coral (under nought: inside it), and which way leads out of it.
    private func gap(_ p: SIMD3<Float>) -> (far: Float, out: SIMD3<Float>) {
        var best: Float = 9, way = SIMD3<Float>(0, 1, 0)
        let c = SeabedShoal.square(p.x, p.z)
        guard c >= 0, p.y < roof[c] else { return (best, way) }
        let wide = SolidShapes.wide, high = SolidShapes.high
        for k in Int(solidFrom[c])..<Int(solidFrom[c + 1]) {
            let h = solids[Int(solidList[k])], r = p - h.mid, f2 = simd_length_squared(r)
            guard f2 < h.reach * h.reach, f2 > 1e-10 else { continue }
            let far = f2.squareRoot()
            guard far - (h.reach - SeabedShoal.sense) < best else { continue }          // (its farthest reach would not come this near)
            let l = SIMD3(simd_dot(h.a0, r), simd_dot(h.a1, r), simd_dot(h.a2, r)) / far
            // how far the shape reaches that way: the farthest of the table's four entries round the direction
            let u = (atan2(l.z, l.x) / (2 * .pi) + 0.5) * Float(wide) - 0.5, w = acos(min(max(l.y, -1), 1)) / .pi * Float(high) - 0.5
            let x0 = Int(u.rounded(.down)), y0 = Int(w.rounded(.down))
            let xa = (x0 + wide) % wide, xb = (x0 + 1 + wide) % wide
            let ya = h.table + min(max(y0, 0), high - 1) * wide, yb = h.table + min(max(y0 + 1, 0), high - 1) * wide
            let m = max(max(tables[ya + xa], tables[ya + xb]), max(tables[yb + xa], tables[yb + xb]), 0)
            let off = far - m * h.size
            if off < best { best = off; way = r / far }
        }
        return (best, way)
    }
    /// A reef fish's whole shape, as balls (where along it, how high, how large; in lengths): its middle, its nose, its
    /// shoulders, its tail, its back and its belly with their fins.
    private static let balls: [(Float, Float, Float)] = [(0, 0, 0.22), (0.42, -0.01, 0.09), (0.24, 0.07, 0.15), (0.24, -0.07, 0.15), (-0.42, 0, 0.17),
                                                         (0.02, 0.25, 0.20), (0.02, -0.25, 0.20), (-0.20, 0.22, 0.14), (-0.20, -0.22, 0.14),
                                                         (-0.22, 0.32, 0.05), (-0.22, -0.32, 0.05), (0.10, 0.27, 0.05), (0.10, -0.27, 0.05), (-0.48, 0.13, 0.04), (-0.48, -0.13, 0.04)]
    /// The highest the sand or a plant reaches under a ball so wide at `q` (a plant can stand up steeply beside it).
    private func heightUnder(_ q: SIMD3<Float>, _ r: Float) -> Float {
        let w = r + 0.03
        return max(height(q.x, q.z), max(height(q.x + w, q.z), height(q.x - w, q.z)), max(height(q.x, q.z + w), height(q.x, q.z - w)))
    }
    /// How far to its side (in lengths) the part of a fish so far `along` it (0.5 its nose ... -0.5 its tail) swings when
    /// its tail's heading is `bend` behind its head's: as the shader draws it.
    private static func swing(_ along: Float, _ bend: Float) -> Float { let d = max(0.2 - along, 0); return bend * d * d / 1.4 }
    /// Whether a reef fish at `p`, heading `yaw` and pitched so, is clear of every rock and coral and of the floor by `spare`.
    private func fits(_ p: SIMD3<Float>, yaw: Float, pitch: Float, long l: Float, spare: Float, bend: Float = 0) -> Bool {
        let a = SIMD3(cos(yaw) * cos(pitch), sin(pitch), sin(yaw) * cos(pitch))
        let side = simd_normalize(simd_cross(a, SIMD3<Float>(0, 1, 0))), up = simd_cross(side, a)
        for (along, high, size) in SeabedShoal.balls {
            let q = p + (a * along + up * high + side * SeabedShoal.swing(along, bend)) * l
            if gap(q).far < size * l + spare || q.y - heightUnder(q, size * l) < size * l + spare { return false }
        }
        return true
    }
    /// Whether a fish could be at `p`: in the water, off the floor and the plants, out of every rock and coral.
    private func open(_ p: SIMD3<Float>, clear: Float = 0.05) -> Bool {
        p.y > height(p.x, p.z) + clear && p.y < surface - 0.10 && gap(p).far > clear
    }
    /// Whether the eye can see a fish at `q`: nothing stands between.
    private func seen(_ q: SIMD3<Float>) -> Bool {
        let from = SIMD3<Float>(0, eye, 0)
        for k in 1...24 {
            let r = from + (q - from) * (Float(k) / 25)
            if r.y < height(r.x, r.z) || gap(r).far < 0 { return false }
        }
        return true
    }
    /// How far off a shoal may go, and how near it may come (for looking at the fish close: FLOW_SHOAL_FAR).
    private static let far = Float(ProcessInfo.processInfo.environment["FLOW_SHOAL_FAR"] ?? "") ?? 12.0
    private static let nearest: Float = 0.10
    /// Somewhere in open water for a shoal to make for: anywhere in what the screens take in, from right before the
    /// eye to far back and from the floor to the surface; more often near than far, and most often where the eye
    /// can see it.
    /// A reef fish (`body`: half its length) keeps a little off the eye, not too far back, and to the reef: never
    /// high over it in open water.
    private func somewhere(from now: SIMD3<Float>? = nil, body: Float = 0, kind: Int = 0) -> SIMD3<Float> {
        let best = now ?? SIMD3<Float>(0, min(eye + 0.1, surface - 0.4), 2.5)
        let reef = body > 0, nearest: Float = reef ? 1.1 : 0.28, farthest = reef ? min(SeabedShoal.far, 7.5) : SeabedShoal.far
        for n in 0..<160 {
            let z = nearest + (farthest - nearest) * pow(rnd(), reef ? 1.3 : 1.7), x = between(-1, 1) * (0.80 * z + 0.05)
            var low = max(height(x, z) + 0.06 + body, eye - 0.07 * z - 0.42 * z - 0.03)
            var high = min(surface - 0.16 - body, eye - 0.07 * z + 0.42 * z + 0.03)
            if kind == 1 { low = max(low, height(x, z) + 0.5); high = min(high, height(x, z) + 1.6) }      // blue tangs: in the water over the reef
            else if reef { high = min(high, height(x, z) + 0.9) }
            guard high > low + 0.02 else { continue }
            let to = SIMD3(x, between(low, high), z)
            guard open(to, clear: 0.10 + body) else { continue }
            if kind > 2, n < 110, gap(to).far > 0.28 { continue }         // those that graze: beside a rock or a coral
            if let now, simd_distance(now, to) < 0.4 { continue }
            if n < 120, rnd() < 0.8, !seen(to) { continue }
            return to
        }
        return best
    }

    private func spawn(_ count: Int, seed: UInt64) {
        state = seed &* 0x2545F4914F6CDD1D &+ 77
        let groups = max(1, (count + 24) / 48)
        schools = (0..<groups).map { _ in
            let at = somewhere()
            return School(at: at, to: at, rest: between(2, 9), pace: 0.1, wide: 0.12, since: 0)
        }
        fish = (0..<count).map { n in
            let s = n % groups
            let off = SIMD3(between(-1, 1), between(-0.5, 0.5), between(-1, 1)) * 0.25
            return Fish(p: schools[s].at + off, yaw: between(-.pi, .pi), pitch: 0, yawing: 0, pitching: 0, speed: 0.04, stray: between(-.pi, .pi),
                        beat: between(0, 6.28), seed: rnd(), bend: 0, amp: 0.5, size: between(0.82, 1.10), school: s, kick: between(0, 0.8))
        }
        for s in 0..<groups {        // the more fish, the more room their shoal takes
            let n = Float(fish.filter { $0.school == s }.count)
            schools[s].wide = 0.050 * pow(max(n, 1), 1 / 3.0) + 0.05
        }
        // The reef fish: more of them the more tetras there are. A pair of clownfish to an anemone the eye can see,
        // the nearest first.
        big = []
        let share = pow(Float(count) / 240, 0.6)
        var homes = anemones.filter { $0.z > 0.9 && $0.z < 7 && abs($0.x) < 0.7 * $0.z }.sorted { $0.z < $1.z }
        for (k, r) in SeabedShoal.reef.enumerated() {
            var left = max(1, Int((Float(r.together) * r.groups * share).rounded()))
            while left > 0 {
                let n = left - r.together == 1 ? left : min(left, r.together)
                left -= n
                let body = 0.55 * r.long
                var home: SIMD3<Float>?
                if k == 1 { while home == nil, !homes.isEmpty { home = over(homes.removeFirst(), body: body) } }
                let at = home ?? somewhere(body: body, kind: k + 1)
                schools.append(School(at: at, to: at, rest: between(2, 9), pace: 0.1, wide: 0.9 * r.long * pow(Float(n), 1 / 3.0) + 0.06, since: 0,
                                      kind: k + 1, home: home, body: body))
                for _ in 0..<n {
                    var p = at
                    for _ in 0..<60 {       // each in open water, clear of the others
                        let q = at + SIMD3(between(-1, 1), between(-0.4, 0.4), between(-1, 1)) * (r.long * 2.5 + 0.1)
                        if open(q, clear: 0.06 + body), !big.contains(where: { simd_distance(fish[$0].p, q) < 0.6 * (fish[$0].long + r.long) }) { p = q; break }
                    }
                    fish.append(Fish(p: p, yaw: between(-.pi, .pi), pitch: 0, yawing: 0, pitching: 0, speed: 0.04, stray: between(-.pi, .pi),
                                     beat: between(0, 6.28), seed: rnd(), bend: 0, amp: 0.5, size: r.long / SeabedShoal.length * between(0.90, 1.08),
                                     school: schools.count - 1, kind: k + 1))
                    big.append(fish.count - 1)
                }
            }
        }
    }
    /// Open water right over an anemone, where the eye can see it: where its clownfish keep.
    private func over(_ a: SIMD3<Float>, body: Float) -> SIMD3<Float>? {
        for k in 0..<30 {
            let p = SIMD3(a.x, a.y + 0.10 + 0.03 * Float(k), a.z)
            if open(p, clear: 0.05 + body) { return seen(p) ? p : nil }
        }
        return nil
    }
    /// Somewhere beside `home` for its clownfish to move to: they never leave it.
    private func beside(_ home: SIMD3<Float>, body: Float) -> SIMD3<Float> {
        for _ in 0..<20 {
            let to = home + SIMD3(between(-0.15, 0.15), between(-0.02, 0.10), between(-0.15, 0.15))
            if open(to, clear: 0.04 + body) { return to }
        }
        return home
    }

    // the fish sorted into boxes, so that each need only look in the boxes round it for its neighbours
    private var boxStart = [Int32](repeating: 0, count: 1025), boxed: [Int32] = []
    private static let reach: Float = 0.15
    private func box(_ p: SIMD3<Float>, _ dx: Int32 = 0, _ dy: Int32 = 0, _ dz: Int32 = 0) -> Int {
        let ix = Int32((p.x / SeabedShoal.reach).rounded(.down)) &+ dx, iy = Int32((p.y / SeabedShoal.reach).rounded(.down)) &+ dy, iz = Int32((p.z / SeabedShoal.reach).rounded(.down)) &+ dz
        return Int(UInt32(bitPattern: (ix &* 73856093) ^ (iy &* 19349663) ^ (iz &* 83492791)) & 1023)
    }
    private func turned(_ a: Float) -> Float { a - 2 * .pi * (a / (2 * .pi)).rounded() }

    private func step(_ dt: Float) {
        angle(dt)
        for s in schools.indices {
            if schools[s].rest > 0 {
                schools[s].rest -= dt
                if schools[s].rest <= 0 {
                    if let home = schools[s].home { schools[s].to = beside(home, body: schools[s].body); schools[s].pace = between(0.03, 0.07) }
                    else { schools[s].to = somewhere(from: schools[s].at, body: schools[s].body, kind: schools[s].kind)
                           schools[s].pace = schools[s].kind == 0 ? between(0.04, 0.10) : between(0.9, 1.6) * SeabedShoal.reef[schools[s].kind - 1].long }
                    schools[s].since = 0
                }
            } else {
                // the place the shoal makes for moves there itself, round whatever is in the way
                let d = schools[s].to - schools[s].at, far = simd_length(d)
                schools[s].since += dt
                if far < 0.06 || schools[s].since > 12 + far / schools[s].pace * 2 {
                    schools[s].rest = schools[s].home != nil ? between(1, 6) : (schools[s].kind == 0 ? between(8, 30) : between(3, 12))
                } else {
                    var at = schools[s].at + d / far * min(schools[s].pace * dt, far)
                    let g = gap(at), body = schools[s].body
                    if g.far < 0.18 + body { at += g.out * (0.18 + body - g.far) }
                    at.y = min(max(at.y, height(at.x, at.z) + 0.10 + body), surface - 0.16 - body)
                    schools[s].at = at
                }
            }
        }
        let old = fish, n = old.count
        var counts = [Int32](repeating: 0, count: 1025)
        for f in old { counts[box(f.p) + 1] += 1 }
        for k in 1...1024 { counts[k] += counts[k - 1] }
        boxStart = counts
        if boxed.count != n { boxed = [Int32](repeating: 0, count: n) }
        var fill = counts
        for (i, f) in old.enumerated() { let b = box(f.p); boxed[Int(fill[b])] = Int32(i); fill[b] += 1 }
        let L = SeabedShoal.length
        if heading.count != n { heading = [SIMD3<Float>](repeating: .zero, count: n); moving = heading }
        for i in 0..<n { heading[i] = old[i].ahead; moving[i] = heading[i] * old[i].speed }
        for i in 0..<n {
            var f = old[i]
            if f.caught >= 2 { continue }                  // (on a line: `angle` moves it)
            let going = f.caught == 1
            let sc = schools[f.school], idle = sc.rest > 0 && !going
            let dir = heading[i], v = moving[i]
            let reef = f.kind > 0, room = f.room, body = 2.4 * room          // (body: half its length, and a little)
            var pressed = false
            let grazes = f.kind > 2 && idle && !going, often: Float = f.kind == 3 || f.kind == 4 ? 1 : 0.4
            var atRock = false
            var pull = SIMD3<Float>.zero          // where it would rather be going, as a push on its course
            var danger: Float = 0                 // how hard something in its way presses it to turn
            // its neighbours: the dozen it finds first within reach
            var seen = 0
            var middle = SIMD3<Float>.zero, way = SIMD3<Float>.zero, shove = SIMD3<Float>.zero
            let apart = 1.6 * L * f.size
            if reef {
                // a reef fish looks at every other: it keeps a body's length off each, and goes with those of its own group
                for j in big where j != i && old[j].caught != 4 {
                    let o = old[j], d = o.p - f.p, far = simd_length(d), least = 0.56 * (f.long + o.long), off = 1.5 * least
                    guard far > 1e-5, far < max(off, 6 * f.long) else { continue }
                    if far < off { pull -= d / far * min((off - far) / (off - least), 1.5) * 1.3 }
                    if far < least { shove -= d / far * (least - far) * 0.5; pressed = true }
                    if o.school == f.school { seen += 1; middle += o.p; way += moving[j] }
                }
            } else {
                // a tetra gives every reef fish room
                for j in big {
                    let d = old[j].p - f.p, far = simd_length(d), r = 0.5 * old[j].long + 0.045
                    guard far < r + 0.10, far > 1e-5 else { continue }
                    let k = min((r + 0.10 - far) / 0.10, 1.5)
                    pull -= d / far * k * 1.6
                    danger = max(danger, k)
                    if far < r { shove -= d / far * (r - far); pressed = true }
                }
            }
            search: for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                let b = box(f.p, dx, dy, dz)
                for k in Int(boxStart[b])..<Int(boxStart[b + 1]) {
                    let j = Int(boxed[k])
                    guard j != i, !reef, old[j].kind == 0 else { continue }
                    let d = old[j].p - f.p, far = simd_length(d)
                    guard far < SeabedShoal.reach, far > 1e-5 else { continue }
                    seen += 1; middle += old[j].p; way += moving[j]
                    if far < apart { pull -= d / far * ((apart - far) / apart) * 1.6 }
                    // two fish are never in the same place: side by side they keep a body's depth apart, nose to tail a body's length
                    let along = abs(simd_dot(d, dir)) / far, least = L * f.size * (0.34 + 0.62 * along)
                    if far < least { shove -= d / far * (least - far) * 0.5 }
                    if seen >= 12 { break search }
                }
            } } }
            if seen > 0 {
                pull += (way / Float(seen) - v) * (idle ? 0.45 : 1.4) * (reef ? 0.5 : 1)      // idling, each faces its own way; on the move, all one way
                pull += (middle / Float(seen) - f.p) * (reef ? 0.35 : 0.9)
            }
            // where its shoal is: no pull while it is among them, more the farther it has strayed
            let g = sc.at - f.p, gd = max(simd_length(g), 1e-4)
            let strayed = simd_smoothstep(sc.wide, sc.wide + 0.9, gd)
            pull += g / gd * (0.18 + 0.6 * strayed) * simd_smoothstep(sc.wide * 0.5, sc.wide, gd)
            // a mind of its own, changing slowly
            f.stray += (rnd() + rnd() + rnd() - 1.5) * 2.2 * dt.squareRoot()
            pull += SIMD3(cos(f.stray), 0.25 * sin(f.stray * 1.7 + f.seed * 9), sin(f.stray)) * (idle ? 0.07 : 0.035)
            // going for the bait, it has nothing else in mind: its nose to the worm
            var baitFar: Float = 9
            if going {
                let l = lines[f.hook], bait = SIMD3(l.x, surface - l.deep - Line.hook - 0.03, l.z), d = bait - (f.p + dir * (0.5 * f.long))
                baitFar = simd_length(d)
                pull = d / max(baitFar, 1e-4) * 1.5
            }
            // the lines: it goes round them, as round a stalk of kelp (but not round the one whose bait it is after)
            for (k, l) in lines.enumerated() where l.state != 5 && !(going && k == f.hook) {
                let low = min(l.end.y, surface - l.deep) - 0.12 - body
                guard f.p.y > low else { continue }
                // (wider round a fish that is fighting on it)
                let wide: Float = (l.state == 3 || l.state == 4 ? 0.30 : 0.05) + body, mid = l.state >= 3 ? SIMD2(l.end.x, l.end.z) : SIMD2(l.x, l.z)
                for q in [f.p, f.p + dir * (0.14 + body)] {
                    let off = SIMD2(q.x, q.z) - mid, far = simd_length(off)
                    if far < wide + 0.10, far > 1e-4 {
                        let push = min((wide + 0.10 - far) / 0.10, 1.5)
                        pull.x += off.x / far * push * 1.2; pull.z += off.y / far * push * 1.2
                        danger = max(danger, push * 0.8)
                    }
                }
            }
            // what is in its way, where it is and a little ahead: rocks and corals ...
            for ahead in 0..<2 {
                let q = f.p + dir * (ahead == 0 ? 0.03 : 0.14 + body), hit = gap(q), keep: Float = 0.11 + body
                if grazes {
                    // grazing, it goes up to the rock, its nose a few centimetres off it
                    // (nose first: its middle no nearer than any other time)
                    let close = ahead == 0 ? 0.04 + body : 0.05
                    if hit.far < close { let k = min((close - hit.far) / close, 1.5); pull += hit.out * k * 1.3; danger = max(danger, k) }
                    else if hit.far < 9, ahead == 0 { pull -= hit.out * 0.22 }
                    if ahead == 1, hit.far < 0.10 { atRock = true }
                } else if hit.far < keep {
                    let k = min((keep - hit.far) / keep, 1.5)
                    pull += hit.out * k * 1.3
                    danger = max(danger, k)
                }
                // ... the sand and the plants ...
                let over = q.y - height(q.x, q.z) - 0.035 - body
                if over < 0.10 {
                    let k = min((0.10 - over) / 0.10, 1.5), c = SeabedShoal.cell
                    let slope = SIMD2(height(q.x + c, q.z) - height(q.x - c, q.z), height(q.x, q.z + c) - height(q.x, q.z - c))
                    let steep = simd_length(slope)
                    pull.y += k * 1.2
                    if steep > 1e-4 { let side = min(steep * 4, 1) * k * 0.9; pull.x -= slope.x / steep * side; pull.z -= slope.y / steep * side }
                    danger = max(danger, k * 0.8)
                }
                // ... the kelp
                let c = SeabedShoal.square(q.x, q.z)
                for n in (c < 0 ? 0..<0 : Int(kelpFrom[c])..<Int(kelpFrom[c + 1])) {
                    let k = kelp[Int(kelpList[n])]
                    let off = SIMD2(q.x - k.x, q.z - k.y), far = simd_length(off)
                    if far < k.z + 0.10 + body, far > 1e-4 {
                        let push = min((k.z + 0.10 + body - far) / 0.10, 1.5)
                        pull.x += off.x / far * push * 1.2; pull.z += off.y / far * push * 1.2
                        danger = max(danger, push * 0.8)
                    }
                }
            }
            let top = surface - 0.13 - (going ? 0.4 * body : body)
            if f.p.y > top - 0.10 { let k = (f.p.y - (top - 0.10)) / 0.10; pull.y -= k * 1.2; danger = max(danger, k * 0.6) }
            // inside what the eye could take in, and never through the eye itself
            let near = reef ? Float(0.9) : SeabedShoal.nearest, shy: Float = reef ? 0.3 : 0.1
            if f.p.z < near + shy { let k = (near + shy - f.p.z) / shy; pull.z += k * 1.4; danger = max(danger, k) }
            if f.p.z > SeabedShoal.far + 1, !going { pull.z -= (f.p.z - SeabedShoal.far - 1) * 1.5 }
            let edge = 0.95 * f.p.z + 0.6
            if abs(f.p.x) > edge { pull.x -= (f.p.x > 0 ? 1 : -1) * min((abs(f.p.x) - edge) * 2, 1.5) }
            pull.y -= v.y * 1.0           // a fish swims level when nothing makes it climb
            let hard = simd_length(pull)
            if hard > 1.6 { pull *= 1.6 / hard }

            // The course it wants: what it has, bent by all of that. It turns towards it, the turn building up and
            // dying away; faster when something is right in its way.
            let wish = v + pull * 0.5 + dir * 0.02
            let wl = max(simd_length(wish), 1e-5)
            let off = turned(atan2(wish.z, wish.x) - f.yaw)
            let quick = (1 + 1.4 * min(danger, 1)) * (reef ? pow(f.size, -0.35) : 1)       // the larger the fish, the wider its turn
            // idling it barely moves; it keeps up with a shoal on its way, and hurries to catch up
            var want = (reef ? (0.10 + 0.25 * f.seed) * f.long : 0.022 + 0.022 * f.seed) + (idle || going ? 0 : sc.pace) + (going ? 0 : 1) * ((reef ? 0.10 : 0.12) * strayed + (reef ? 0.10 : 0.10) * max(simd_dot(pull, dir), -0.06))
            if going { want = min(0.03 + 0.5 * baitFar, 1.3 * f.long) }
            if reef {
                let yawTo = min(max(off * 2.6 * quick, -3.2 * quick), 3.2 * quick)
                f.yawing += (yawTo - f.yawing) * min(1, 5.5 * quick * dt)
            } else {
                f.kick -= dt; f.burst -= dt
                if f.kick <= 0 || (danger > 0.5 && f.burst < -0.10) {
                    // a kick: where it would go now, and a little off that of its own accord
                    let calm = idle && strayed < 0.05 && danger < 0.2
                    let till = calm ? between(0.5, 1.4) : 0.30 + 0.20 * (rnd() + rnd())
                    f.kick = till
                    f.burst = calm ? 0.13 : 0.17 + 0.06 * min(danger, 1)
                    f.peak = min(max(want, 0.012) * till / (0.8 * (1 - exp(-till / 0.8))), danger > 0.3 ? 0.14 : 0.4)        // (so that from kick to kick it goes as fast as it wants)
                    f.aim = off + 0.35 * (rnd() + rnd() + rnd() - 1.5) * 2 * (danger > 0.2 ? 0.33 : 1)
                    f.aim = min(max(f.aim, -2.4), 2.4)
                }
                let yawTo: Float = f.burst > 0 ? min(max(f.aim / max(f.burst, 0.07), -9), 9) : (danger > 0.3 ? min(max(off * 2.6 * quick, -3.2 * quick), 3.2 * quick) : 0)
                f.yawing += (yawTo - f.yawing) * min(1, (f.burst > 0 ? 22 : 9) * dt)
                f.aim -= f.yawing * dt
            }
            f.yaw = turned(f.yaw + f.yawing * dt)
            let steep: Float = reef ? (going ? 0.5 : 0.26) : 0.45
            let climb = min(max(asin(min(max(wish.y / wl, -1), 1)), -steep), steep)
            var pitchTo = min(max((climb - f.pitch) * 2.4 * quick, -1.6), 1.6) * (reef || f.burst > 0 || danger > 0.3 ? 1 : 0.2)
            let biting = reef && f.burst > 0
            if biting { pitchTo = f.burst > 0.20 ? -2.6 : 1.6 }          // (down fast, and up again)
            f.pitching += (pitchTo - f.pitching) * min(1, (biting ? 16 : 5) * dt)
            f.pitch = min(max(f.pitch + f.pitching * dt, reef ? (biting ? -0.62 : (going ? -0.5 : -0.3)) : -0.6), reef ? (going ? 0.5 : 0.3) : 0.6)
            if reef {
                want *= (1 - 0.35 * min(abs(f.yawing) / 3, 1)) * (1 - 0.6 * min(danger, 1))        // it slows to turn, and before what is in its way
                // a bite: a nod of the head, 0.4 s long
                f.kick -= dt; f.burst -= dt
                if grazes, atRock, f.kick <= 0 {
                    f.kick = between(0.9, 2.1) / often
                    if fits(f.p + dir * 0.02, yaw: f.yaw, pitch: -0.66, long: f.long, spare: 0.05, bend: f.bend) { f.burst = 0.42 }      // (only where the whole nod is clear)
                }
                if f.burst > 0 { want *= 0.2; f.yawing *= 0.7 }
                f.speed = min(max(f.speed + (want - f.speed) * min(1, 2.2 * dt), 0.004), min(2.2 * f.long, 0.30))
            } else if f.burst > 0 {
                f.speed = min(f.speed + (f.peak - f.speed) * min(1, 14 * dt), 0.5)
            } else {
                f.speed = max(f.speed * exp(-dt / 0.8), 0.004)
            }
            // (pushed off a neighbour it has drifted into, but gently: nothing ever hops)
            let sl = simd_length(shove), most = (pressed ? (reef ? 0.30 : 0.60) : 0.05) * dt
            f.p += f.ahead * (f.speed * dt) + (sl > most ? shove * (most / sl) : shove)
            // (and should all that ever fail, it is still not let into anything)
            if reef {
                // its whole shape, as five balls: its middle, towards its nose and its tail, its back and its belly
                let a = f.ahead, l = f.long
                var side = simd_cross(a, SIMD3<Float>(0, 1, 0)); side = simd_normalize(side)
                let up = simd_cross(side, a)
                var floor = height(f.p.x, f.p.z) + 2.15 * room, held = false
                let from = f.p
                var deepIn = false
                for (along, high, size) in SeabedShoal.balls {
                    let q = f.p + (a * along + up * high + side * SeabedShoal.swing(along, f.bend)) * l, hit = gap(q), least = size * l + 0.04
                    if hit.far < least { f.p += hit.out * min(least - hit.far, (least - hit.far > 0.03 ? 1.2 : 0.6) * dt); f.speed *= 0.85; held = true; if least - hit.far > 0.03 { deepIn = true } }
                    floor = max(floor, heightUnder(q, size * l) + size * l + 0.015 + f.p.y - q.y)
                }
                let c = SeabedShoal.square(f.p.x, f.p.z)
                for n in (c < 0 ? 0..<0 : Int(kelpFrom[c])..<Int(kelpFrom[c + 1])) {
                    let k = kelp[Int(kelpList[n])], off = SIMD2(f.p.x - k.x, f.p.z - k.y), far = simd_length(off)
                    if far < k.z + body, far > 1e-4 { let out = min(k.z + body - far, 0.2 * dt); f.p.x += off.x / far * out; f.p.z += off.y / far * out }
                }
                if f.p.y < floor + 0.012 { held = true; f.speed *= 0.8 }
                // (up against something, it goes no farther into it: it stops, and is moved clear)
                // (and off every line: each part of it, from the hook up)
                for (k, line) in lines.enumerated() where line.state != 5 && !(going && k == f.hook) {
                    let mid = line.state >= 3 ? SIMD2(line.end.x, line.end.z) : SIMD2(line.x, line.z), low = min(line.end.y, surface - line.deep) - 0.09
                    for (along, high, size) in SeabedShoal.balls {
                        let q = f.p + (a * along + up * high + side * SeabedShoal.swing(along, f.bend)) * l
                        guard q.y > low - size * l else { continue }
                        let off = SIMD2(q.x, q.z) - mid, far = simd_length(off), least = size * l + 0.02
                        if far < least, far > 1e-4 { let out = min(least - far, 0.5 * dt); f.p.x += off.x / far * out; f.p.z += off.y / far * out; held = true }
                    }
                }
                let moved = f.p - from, ml = simd_length(moved)
                let cap: Float = (deepIn ? 1.2 : 0.6) * dt
                if ml > cap { f.p = from + moved * (cap / ml) }        // (never so far at once that it shows)
                if held { f.p -= a * (f.speed / 0.8 * dt * 0.9) }
                f.p.y = min(max(f.p.y, min(floor + 0.022, f.p.y + 0.45 * dt)), surface - 0.07 - 2.15 * room)
                f.p.z = max(f.p.z, near)
            } else {
                if danger > 0.05 {
                    let hit = gap(f.p)
                    if hit.far < 0.022 { f.p += hit.out * min(0.022 - hit.far, hit.far < 0.004 ? 1 : 0.12 * dt) }
                    let nose = gap(f.p + f.ahead * (0.5 * f.long))        // (it kicks fast: its nose is looked at too)
                    if nose.far < 0.014 {       // (it goes no farther in: it stops, and is moved clear)
                        f.p -= f.ahead * (f.speed * dt); f.speed *= 0.6
                        f.p += nose.out * min(0.014 - nose.far, 0.6 * dt)
                        let again = gap(f.p + f.ahead * (0.5 * f.long))
                        if again.far < 0.006 { f.p += again.out * min(0.006 - again.far, 0.6 * dt) }
                    }
                }
                for line in lines where line.state != 5 && f.p.y > min(line.end.y, surface - line.deep) - 0.10 {
                    let mid = line.state >= 3 ? SIMD2(line.end.x, line.end.z) : SIMD2(line.x, line.z)
                    for q in [f.p, f.p + f.ahead * (0.5 * f.long)] {
                        let off = SIMD2(q.x, q.z) - mid, far = simd_length(off)
                        if far < 0.022, far > 1e-4 { let out = min(0.022 - far, 0.5 * dt); f.p.x += off.x / far * out; f.p.z += off.y / far * out }
                    }
                }
                let n = f.p + f.ahead * (0.5 * f.long)
                f.p.y = min(max(f.p.y, height(f.p.x, f.p.z) + 0.022, min(height(n.x, n.z) + 0.015 + f.p.y - n.y, f.p.y + 0.5 * dt)), surface - 0.07)
                f.p.z = max(f.p.z, SeabedShoal.nearest)
            }
            // turning, it bends into the turn; its tail beats with its speed
            let most_: Float = reef ? (f.kind == 2 ? 0.60 : 0.45) : 0.85, own = reef ? f.size.squareRoot() : 1
            if reef {
                // (the tail comes round in the time the fish takes to swim its own length, or a little under a second hovering)
                let follow = min(max(f.long / max(f.speed, 0.01), 0.30), 0.80)
                f.bend = min(max(f.bend + (f.yawing - f.bend / follow) * dt, -most_), most_)
                // its breast fins: so many beats a second for its speed and its size, wider the faster up to a length a second
                let pace = f.speed / f.long
                f.beat = (f.beat + dt * 2 * .pi * min((0.81 + 0.76 * pace) * pow(0.28 / f.long, 0.36), 4.5)).truncatingRemainder(dividingBy: 2 * .pi)
                f.row += (min(0.22 + 0.78 * pace + 0.15 * min(abs(f.yawing), 2) + (biting ? 0.5 : 0), 1) - f.row) * min(1, 4 * dt)
                // its tail: a tang's still unless it hurries; a clownfish's always going; the others' with their speed
                let tail: Float = f.kind == 2 ? 0.55 + 0.5 * pace : (f.kind >= 5 ? 0.12 + 0.55 * pace : 1.2 * max(pace - 1.9, 0))
                f.amp += (min(tail, 1.7) - f.amp) * min(1, 4 * dt)
                _ = own
            } else {
                // in the burst its tail beats, harder the faster the kick, and it bends into its turn; gliding it is straight and still
                f.bend = min(max(f.bend + (f.yawing - f.bend / 0.22) * dt, -most_), most_)
                let hard = f.burst > 0 ? min(0.55 + f.peak / 0.12, 1.6) : 0.05
                f.amp += (hard - f.amp) * min(1, (f.burst > 0 ? 18 : 9) * dt)
                if f.burst > -0.08 { f.beat = (f.beat + dt * 2 * .pi * 6.0).truncatingRemainder(dividingBy: 2 * .pi) }
            }
            fish[i] = f
        }
    }

    /// The fish as they are at `time`: between the two steps it falls between.
    private func write(at time: Double) {
        let back = Float(min(max((clock - time) / SeabedShoal.tick, 0), 2))
        let a = back <= 1 ? was : was2, b = back <= 1 ? fish : was, t = back <= 1 ? 1 - back : 2 - back
        guard a.count == fish.count, b.count == fish.count else { return }
        let n = fish.count
        if between.count != n { between = fish }
        for i in 0..<n {
            var f = b[i]
            let o = a[i]
            f.p = o.p + (f.p - o.p) * t
            f.yaw = o.yaw + turned(f.yaw - o.yaw) * t
            f.pitch = o.pitch + (f.pitch - o.pitch) * t
            var beat = f.beat - o.beat
            if beat < 0 { beat += 2 * .pi }
            f.beat = o.beat + beat * t
            f.bend = o.bend + (f.bend - o.bend) * t
            f.amp = o.amp + (f.amp - o.amp) * t
            between[i] = f
        }
        if order.count != n { order = Array(0..<n) }
        order.sort { between[$0].p.z > between[$1].p.z }       // (nearly in order already, from the frame before)
        var out: [SIMD4<Float>] = []
        out.reserveCapacity(n * 4)
        runs = []
        for i in order {
            let f = between[i]
            if f.caught == 4 || a[i].caught == 4 { continue }          // (out of the water)
            let ahead = f.ahead
            var side = simd_cross(ahead, SIMD3<Float>(0, 1, 0))
            side = simd_length(side) > 1e-4 ? simd_normalize(side) : SIMD3(0, 0, 1)
            let up = simd_cross(side, ahead)
            let model = f.kind > 0 ? 1 + f.kind : (f.p.z < 2.2 ? 1 : 0)
            if let l = runs.last, l.model == model { runs[runs.count - 1].count += 1 } else { runs.append((model, out.count / 4, 1)) }
            out.append(SIMD4(f.p, SeabedShoal.length * f.size))
            out.append(SIMD4(ahead.x, up.x, side.x, f.beat))
            // (a reef fish's: its own number in tens, how wide its breast fins beat in ones, and after the point half how hard its tail beats)
            out.append(SIMD4(ahead.y, up.y, side.y, f.kind > 0 ? (f.seed * 99).rounded(.down) * 10 + (min(max(f.row, 0), 1) * 9).rounded() + min(f.amp * 0.5, 0.99)
                                                               : (f.seed * 999).rounded(.down) + min(f.amp * 0.5, 0.99)))
            out.append(SIMD4(ahead.z, up.z, side.z, f.bend))
        }
        rig(into: &out)
        places = out
    }

    /// For testing (main's --fishcheck): the fish swum for so many seconds, and the worst of what was found. For a reef
    /// fish, points all round its outline (nose, tail, back, belly, flanks) against the rocks, the corals and the floor;
    /// how near two reef fish came, in body lengths; how near a tetra came to a reef fish's middle, in the reef fish's lengths.
    func check(scene: SeabedScene, version: Int, count: Int, seconds: Double) -> String {
        _ = update(time: 0, scene: scene, version: version, count: count)
        var solid: Float = 9, floor: Float = 9, pair: Float = 9, tetra: Float = 9, eyeZ: Float = 9, fast: Float = 0, hop: Float = 0
        var worst = "", lineGap: Float = 9
        var small: Float = 9, smallFloor: Float = 9, mean: Float = 0, tally: Float = 0, still: Float = 0, stills: Float = 0
        var t = 0.0
        while t < seconds {
            t += SeabedShoal.tick
            let before = fish
            _ = update(time: t, scene: scene, version: version, count: count)
            for (i, f) in fish.enumerated() where f.kind == 0 {
                let a = f.ahead
                for x in [Float(0.5), 0, -0.5] { let q = f.p + a * (x * f.long); small = min(small, gap(q).far); smallFloor = min(smallFloor, q.y - height(q.x, q.z)) }
                mean += f.speed; tally += 1
                if schools[f.school].rest > 0 { still += f.speed; stills += 1 }
                hop = max(hop, simd_distance(f.p, before[i].p) / Float(SeabedShoal.tick))
            }
            for (n, i) in big.enumerated() where fish[i].caught < 2 {
                let f = fish[i], a = f.ahead, l = f.long
                var side = simd_cross(a, SIMD3<Float>(0, 1, 0)); side = simd_normalize(side)
                let up = simd_cross(side, a)
                for (x, y, z) in [(Float(0.5), Float(0), Float(0)), (-0.5, 0, 0), (-0.5, 0.14, 0), (-0.5, -0.14, 0), (0.1, 0.25, 0), (0.1, -0.25, 0), (-0.2, 0.3, 0), (-0.2, -0.3, 0), (-0.3, 0.2, 0), (-0.3, -0.2, 0), (0.42, 0.06, 0), (0.42, -0.07, 0),
                                  (0.15, 0, 0.08), (0.15, 0, -0.08), (0.3, 0.12, 0), (0.3, -0.12, 0)] {
                    let q = f.p + (a * x + up * y + side * (z + SeabedShoal.swing(x, f.bend))) * l
                    let g = gap(q).far, h = q.y - height(q.x, q.z)
                    if g < solid || h < floor, min(g, h) < 0.005 { worst = String(format: "t %.1f kind %d point (%.2f %.2f %.2f) rock %.3f floor %.3f pitch %.2f burst %.2f speed %.2f idle %d p (%.2f %.2f %.2f) home %d", t, f.kind, x, y, z, g, h, f.pitch, f.burst, f.speed, schools[f.school].rest > 0 ? 1 : 0, f.p.x, f.p.y, f.p.z, schools[f.school].home != nil ? 1 : 0) }
                    solid = min(solid, g); floor = min(floor, h)
                }
                eyeZ = min(eyeZ, f.p.z - 0.5 * l)
                fast = max(fast, f.speed); hop = max(hop, simd_distance(f.p, before[i].p) / Float(SeabedShoal.tick))
                for line in lines where line.state != 5 {        // (how near its outline came to a line it was not after)
                    if f.caught == 1, lines[f.hook].x == line.x { continue }
                    let mid = line.state >= 3 ? SIMD2(line.end.x, line.end.z) : SIMD2(line.x, line.z)
                    for (x, y) in [(Float(0.5), Float(0)), (0.25, 0.1), (0.25, -0.1), (0, 0.2), (0, -0.2), (-0.25, 0.2), (-0.25, -0.2), (-0.5, 0)] {
                        let q = f.p + (a * x + up * y + side * SeabedShoal.swing(x, f.bend)) * l
                        if q.y > min(line.end.y, surface - line.deep) - 0.05 { lineGap = min(lineGap, simd_distance(SIMD2(q.x, q.z), mid)) }
                    }
                }
                for j in big[(n + 1)...] where fish[j].caught < 2 { pair = min(pair, simd_distance(f.p, fish[j].p) / (0.5 * (l + fish[j].long))) }
                for o in fish where o.kind == 0 {       // (1: on the surface of the rounded shape the reef fish and its fins fill)
                    let d = (o.p - f.p) / l, e = SIMD3(simd_dot(d, a) / 0.52, simd_dot(d, up) / 0.40, simd_dot(d, side) / 0.12)
                    if simd_length(d) < 1 { tetra = min(tetra, simd_length(e)) }
                }
            }
        }
        if !worst.isEmpty { print(worst) }
        print(String(format: "%d lines (", lines.count) + lines.map { String(format: "x %.2f z %.2f hook %.2f m down", $0.x, $0.z, $0.deep) }.joined(separator: "; ")
              + String(format: "); %d nibbles, %d catches; a free reef fish's outline to a line %.3f m; surface %.2f, eye %.2f", nibbles, catches, lineGap, surface, eye))
        let homes = schools.filter { $0.home != nil }.count
        print(String(format: "tetras: nose, middle and tail to rock or coral %.3f m, to floor or plant %.3f m; mean speed %.3f m/s, in a shoal that is staying %.3f, in one on its way %.3f", small, smallFloor, mean / max(tally, 1), still / max(stills, 1), (mean - still) / max(tally - stills, 1)))
        return String(format: "%d fish, %d reef fish, %d anemone homes; outline to rock or coral %.3f m, to floor or plant %.3f m; two reef fish %.2f lengths; tetra to reef fish %.2f (1: touching); nearest the eye %.2f m; fastest %.2f m/s, moved %.2f m/s",
                      fish.count, big.count, homes, solid, floor, pair, tetra, eyeZ, fast, hop)
    }

    /// One of each kind in a row before the eye, side on, so many metres off (FLOW_FISH_SHOW; FLOW_FISH_YAW turns them).
    private static let show = Float(ProcessInfo.processInfo.environment["FLOW_FISH_SHOW"] ?? "")
    private func specimens(at z: Float, time: Double) {
        let yaw = (Float(ProcessInfo.processInfo.environment["FLOW_FISH_YAW"] ?? "") ?? 0) * .pi / 180
        var x: Float = -0.5 * (SeabedShoal.reef.reduce(0) { $0 + $1.long + 0.03 } + 0.05)
        fish = []
        let only = Int(ProcessInfo.processInfo.environment["FLOW_FISH_ONLY"] ?? "")
        for k in 0...SeabedShoal.reef.count {
            let long = k == 0 ? SeabedShoal.length : SeabedShoal.reef[k - 1].long
            if let only { if k != only { continue }; x = -0.5 * long }
            fish.append(Fish(p: SIMD3(x + 0.5 * long, eye, z), yaw: yaw, pitch: 0, yawing: 0, pitching: 0, speed: 0.05, stray: 0,
                             beat: Float(time * 6).truncatingRemainder(dividingBy: 2 * .pi), seed: 0.37, bend: Float(ProcessInfo.processInfo.environment["FLOW_FISH_BEND"] ?? "") ?? 0, amp: k == 0 || k == 2 ? 0.8 : (k >= 5 ? 0.5 : 0), size: long / SeabedShoal.length, school: 0, row: 0.9, kind: k))
            x += long + 0.03
        }
        was = fish; was2 = fish; clock = time
        write(at: time)
    }

    /// Moves the fish on to `time` and returns them as the shaders' SbRock, the farthest first, and the runs of
    /// them drawn from one model each.
    func update(time: Double, scene: SeabedScene, version: Int, count: Int) -> (places: [SIMD4<Float>], runs: [(model: Int, from: Int, count: Int)]) {
        lock.lock(); defer { lock.unlock() }
        if groundOf != version { survey(scene); groundOf = version; asked = -1 }
        guard count > 0 else { return ([], []) }
        if let z = SeabedShoal.show { specimens(at: z, time: time); return (places, runs) }
        if asked != count * 2 + (seabedFishing ? 1 : 0) {
            asked = count * 2 + (seabedFishing ? 1 : 0)
            place()
            spawn(count, seed: scene.seed)
            let more = Int(ProcessInfo.processInfo.environment["FLOW_SHOAL_RUN"] ?? "") ?? 0      // (to see them some seconds later)
            for _ in 0..<(450 + more * 30) { step(1.0 / 30) }        // already settled into shoals when first seen
            was = fish; was2 = fish
            clock = time
            write(at: time)
            shown = time
            return (places, runs)
        }
        // The fish are moved on in steps of a thirtieth of a second, however many screens ask and however often.
        let gone = time - clock
        if abs(gone) > 0.5 {
            if gone > 0 { was2 = was; was = fish; step(Float(SeabedShoal.tick)) }
            clock = time
        } else {
            while clock < time { was2 = was; was = fish; step(Float(SeabedShoal.tick)); clock += SeabedShoal.tick }
        }
        if shown != time { write(at: time); shown = time }
        return (places, runs)
    }
}
