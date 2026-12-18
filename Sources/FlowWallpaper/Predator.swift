import Foundation
import simd

/// The hunter of the Sea Floor: one great barracuda (the last of `SeabedShoal.reef`; Assets/reef8.mesh), when the
/// Predator switch is on. It is a fish like the others (`SeabedShoal.step` moves it, round the rocks and off the
/// floor), with a mind of its own, kept in `Hunt`:
///
/// - **At peace** (mode 0). It cruises slowly from place to place in wide turns and hangs still between, as a
///   barracuda does. The others only give it room.
/// - **Stalking** (1). When it is hungry again it picks a fish the eye can see, in open water: a tetra most often, now
///   and then one of the smaller reef fish (never a clownfish: those keep to their anemone). It closes on it slowly,
///   bringing its nose round onto it. The fish near it edge away.
/// - **Striking** (2). Near enough, its nose on the fish and clear water between: it goes, from a crawl to 3 m/s in
///   a fifth of a second. Every fish near it or before it takes fright and starts away, out of its path to either
///   side; the shoals it came at make off for another place. It is decided as it goes whether this strike takes
///   (two in five do; the third in a row always): one that takes follows the fish, one that does not goes for where
///   the fish was and through.
/// - **Swallowing** (3). The fish is gone; the hunter shakes its head and glides on. Then peace for two to four
///   minutes. The fish it ate comes back in from beside the picture after a while, as a fish taken by a line does.
/// - **After a miss** (4). It glides on, and is hungry again in under a minute.
struct Hunt {
    var fish = -1                       // which fish is the hunter (-1: there is none)
    var mode = 0
    var t: Float = 0, wait: Float = 40  // how long in this mode; at peace, how long till it hunts again
    var prey = -1, takes = false
    var aim = SIMD3<Float>.zero         // where the prey was when it struck
    var at = SIMD3<Float>.zero, dir = SIMD3<Float>(1, 0, 0)       // the hunter as it was at this step's start
    var eaten: [(fish: Int, wait: Float)] = []
    var misses = 0                      // in a row
    var strikes = 0, kills = 0
    /// How much faster than a fish of its size at peace it turns.
    var agile: Float { mode == 2 ? (takes ? 4.5 : 1.2) : (mode == 1 ? 1.5 : 1) }
}

extension SeabedShoal {
    /// The hunter's kind.
    static var hunter: Int { reef.count }
    /// Its shape as balls (see `balls`): long and narrow.
    static let slim: [(Float, Float, Float)] = [(0, 0, 0.085), (0.40, -0.008, 0.04), (0.22, 0, 0.075), (-0.22, 0, 0.075), (-0.43, 0, 0.11),
                                                (-0.12, 0.07, 0.06), (-0.22, -0.07, 0.05)]
    static let strikeSpeed: Float = 3.0

    /// Moves the hunt on: called once a step, before the fish are moved.
    func prowl(_ dt: Float) {
        // those it ate come back, from out of sight
        for k in hunt.eaten.indices.reversed() {
            hunt.eaten[k].wait -= dt
            guard hunt.eaten[k].wait <= 0 else { continue }
            let i = hunt.eaten.remove(at: k).fish
            var f = fish[i]
            let sc = schools[f.school]
            f.p = aside(body: f.kind == 0 ? 0 : 0.55 * f.long, near: sc.at)
            f.caught = 0; f.hook = -1; f.pitch = 0; f.bend = 0; f.amp = 0.3; f.speed = 0.05; f.yawing = 0; f.pitching = 0; f.fear = 0
            f.yaw = atan2(sc.at.z - f.p.z, sc.at.x - f.p.x)
            fish[i] = f
        }
        guard hunt.fish >= 0 else { return }
        let h = fish[hunt.fish], mouth = h.p + h.ahead * (0.47 * h.long)
        hunt.at = h.p; hunt.dir = h.ahead
        hunt.t += dt
        switch hunt.mode {
        case 0:
            guard hunt.t > hunt.wait else { break }
            if let prey = quarry(for: h) { hunt.prey = prey; hunt.mode = 1; hunt.t = 0 } else { hunt.wait += 5 }
        case 1:
            let q = fish[hunt.prey]
            // (taken by a line meanwhile, or not to be had: it lets it be, and looks for another soon)
            guard q.caught == 0, hunt.t < 16 else { hunt.mode = 0; hunt.t = 0; hunt.wait = between(3, 9); hunt.prey = -1; break }
            let d = q.p - mouth, far = simd_length(d)
            guard far > 0.3, far < 1.2, simd_dot(d / far, h.ahead) > 0.93, clearWay(mouth, q.p + d / far * 0.9) else { break }
            hunt.mode = 2; hunt.t = 0; hunt.strikes += 1
            hunt.takes = hunt.misses >= 2 || rnd() < 0.4
            hunt.aim = q.p
            // the shoals it comes at make off
            for s in schools.indices where schools[s].home == nil && s != h.school && (s == q.school || simd_distance(schools[s].at, h.p) < 1.6) {
                var to = schools[s].at, most: Float = 0
                for _ in 0..<6 {
                    let c = somewhere(from: schools[s].at, body: schools[s].body, kind: schools[s].kind), off = simd_distance(c, h.p)
                    if off > most { most = off; to = c }
                }
                schools[s].to = to; schools[s].rest = 0; schools[s].since = 0
                schools[s].pace = schools[s].kind == 0 ? 0.32 : 2.4 * SeabedShoal.reef[schools[s].kind - 1].long
            }
        case 2:
            let q = fish[hunt.prey], d = q.p - mouth, far = simd_length(d)
            let reach = q.kind == 0 ? Float(0.20) : 0.5 * q.long + 0.12
            if hunt.takes, q.caught == 0, far < reach, far < 0.07 || simd_dot(d / max(far, 1e-4), h.ahead) > 0.4 {
                var e = q
                e.caught = 4; e.hook = -1; e.p.y = surface + 6
                fish[hunt.prey] = e
                hunt.eaten.append((hunt.prey, between(40, 90)))
                hunt.mode = 3; hunt.t = 0; hunt.misses = 0; hunt.kills += 1; hunt.prey = -1
            } else if hunt.t > (hunt.takes ? 1.6 : 0.8) || q.caught != 0 || (!hunt.takes && simd_dot(hunt.aim - mouth, h.ahead) < 0) {
                hunt.mode = 4; hunt.t = 0; hunt.misses += 1; hunt.prey = -1
            }
        case 3:
            if hunt.t > 1.6 { hunt.mode = 0; hunt.t = 0; hunt.wait = between(120, 240) }
        default:
            if hunt.t > 1.2 { hunt.mode = 0; hunt.t = 0; hunt.wait = between(20, 45); hunt.prey = -1 }
        }
    }

    /// A fish for the hunter to go after: free, in open water where the eye sees it, not too near and not too far.
    private func quarry(for h: Fish) -> Int? {
        let small = rnd() < 0.2          // (one hunt in five, a reef fish)
        var found: [(i: Int, far: Float)] = []
        for (i, f) in fish.enumerated() where i != hunt.fish && f.caught == 0 && f.kind != 2 && f.long <= 0.15 && (f.kind > 0) == small {
            guard f.p.z > 2.6, f.p.z < 7.5, abs(f.p.x) < 0.7 * f.p.z else { continue }
            // (a tetra in the thick of its shoal: the strike goes in among them)
            if f.kind == 0, simd_distance(f.p, schools[f.school].at) > schools[f.school].wide + 0.2 { continue }
            let far = simd_distance(f.p, h.p)
            guard far > 1.0, far < 5.5, f.p.y - height(f.p.x, f.p.z) > 0.18, f.p.y < surface - 0.25 else { continue }
            found.append((i, far + between(0, 1.2)))
        }
        found.sort { $0.far < $1.far }
        for c in found.prefix(8) where open(fish[c.i].p, clear: 0.14) && seen(fish[c.i].p) { return c.i }
        return small ? nil : found.first?.i
    }

    /// Whether the hunter can go straight from `a` to `b`: no rock, coral or plant near the way.
    private func clearWay(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
        for k in 1...8 {
            let p = a + (b - a) * (Float(k) / 8)
            if gap(p).far < 0.17 || p.y - height(p.x, p.z) < 0.17 || p.y > surface - 0.15 { return false }
        }
        return true
    }

    /// The hunter's course while it hunts: straight for its prey. Returns how fast it wants to go, or -1 at peace
    /// (then `pull` is left as it was: it goes where its own slow way takes it).
    func pursue(_ f: Fish, _ dir: SIMD3<Float>, _ pull: inout SIMD3<Float>) -> Float {
        guard hunt.mode == 1 || hunt.mode == 2, hunt.prey >= 0 else { return -1 }
        let q = fish[hunt.prey], nose = f.p + dir * (0.47 * f.long)
        var to = q.p
        if hunt.mode == 2 {
            // (one that takes: where the fish will be when it gets there. One that does not: where the fish was)
            to = hunt.takes ? q.p + q.ahead * (q.speed * min(simd_distance(q.p, nose) / max(f.speed, 0.5), 0.3)) : hunt.aim + dir * 0.5
        }
        let d = to - nose, far = max(simd_length(d), 1e-4)
        pull = d / far * 1.6
        return hunt.mode == 2 ? SeabedShoal.strikeSpeed : min(max(0.10 + 0.45 * (far - 0.9), 0.06), 0.45)
    }

    /// The hunter's speed: at peace it gathers way and loses it slowly; striking, it is at full speed in a fifth of
    /// a second; after, it glides.
    func hunterPace(_ speed: Float, want: Float, chase: Float, danger: Float, _ dt: Float) -> Float {
        var to = want
        if chase >= 0 { to = hunt.mode == 2 ? chase : chase * (1 - 0.5 * min(danger, 1)) }
        else if hunt.mode >= 3 { to = min(want, 0.2) }
        let rate: Float = hunt.mode == 2 ? 9 : (speed > to ? 0.9 : 1.6)
        return min(max(speed + (to - speed) * min(1, rate * dt), 0.004), 3.5)
    }

    /// What the hunter does to another fish: stalking, those near it edge away; striking, every fish near it or
    /// before it takes fright (`fear`, which dies away in a second or two), and goes from it and out of its path.
    /// A clownfish goes down into its anemone instead.
    /// `late`: the one fish a strike that takes is after. It sees it too late: it swims off, but makes no start.
    func scare(_ f: inout Fish, _ pull: inout SIMD3<Float>, _ dt: Float, late: Bool) {
        let d = f.p - hunt.at, far = max(simd_length(d), 1e-4)
        if hunt.mode == 2 {
            let reach: Float = simd_dot(d, hunt.dir) > 0.5 * far ? 1.7 : 0.9
            if far < reach { f.fear = max(f.fear, min(late ? 0.28 : 1, 0.3 + 1.2 * (1 - far / reach))) }
        } else if hunt.mode == 1, far < 0.8 {
            pull += d / far * (0.6 * (1 - far / 0.8))
        }
        guard f.fear > 0.02 else { f.fear = 0; return }
        var away = d / far
        if let home = schools[f.school].home {
            let down = home - f.p, l = simd_length(down)
            if l > 0.03 { away = down / l }
        } else {
            let side = d - hunt.dir * simd_dot(d, hunt.dir), sl = simd_length(side)
            if sl > 1e-4 { away += side / sl * 0.8 }
            away.y *= away.y < 0 ? 0.3 : 0.6           // (level, mostly: never hard down at the floor)
            away = simd_normalize(away)
        }
        // (a reef fish keeps more of its mind: it still gives its own kind room)
        pull = f.kind > 0 ? pull * (1 - 0.3 * f.fear) + away * (1.3 * f.fear) : pull * (1 - 0.7 * f.fear) + away * (1.7 * f.fear)
        f.fear = max(f.fear - dt / 1.6, 0)
    }
}
