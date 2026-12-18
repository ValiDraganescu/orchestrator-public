import Foundation
import simd

// Aids for trying the Sea Floor's fish without the desktop: `--fishcheck` (main.swift) and the row of specimens
// (FLOW_FISH_SHOW). Nothing here runs in the wallpaper itself.
extension SeabedShoal {
    /// For testing (main's --fishcheck): the fish swum for so many seconds, and the worst of what was found. For a reef
    /// fish, points all round its outline (nose, tail, back, belly, flanks) against the rocks, the corals and the floor;
    /// how near two reef fish came, in body lengths; how near a tetra came to a reef fish's middle, in the reef fish's lengths.
    func check(scene: SeabedScene, version: Int, count: Int, seconds: Double) -> String {
        _ = update(time: 0, scene: scene, version: version, count: count)
        var solid: Float = 9, floor: Float = 9, pair: Float = 9, tetra: Float = 9, eyeZ: Float = 9, fast: Float = 0, hop: Float = 0
        var worst = "", lineGap: Float = 9
        var small: Float = 9, smallFloor: Float = 9, mean: Float = 0, tally: Float = 0, still: Float = 0, stills: Float = 0
        var mode = 0, hunterRock: Float = 9, hunterFloor: Float = 9, hunterFast: Float = 0, tetraFast: Float = 0, story = ""
        var t = 0.0
        while t < seconds {
            t += SeabedShoal.tick
            let before = fish
            _ = update(time: t, scene: scene, version: version, count: count)
            if hunt.fish >= 0 {         // the hunter: what it did and when, and how near its outline came to anything
                let f = fish[hunt.fish], a = f.ahead
                if hunt.mode != mode {
                    mode = hunt.mode
                    story += String(format: "  %.1f s: %@ (at %.1f %.1f %.1f)", t, ["at peace", "stalking", "strikes", "has it", "missed"][mode], f.p.x, f.p.y, f.p.z)
                    if mode == 2, hunt.prey >= 0 { let q = fish[hunt.prey]; story += String(format: " at a %@ at %.1f %.1f %.1f, %@", q.kind == 0 ? "tetra" : SeabedShoal.reef[q.kind - 1].name, q.p.x, q.p.y, q.p.z, hunt.takes ? "to take it" : "to miss") }
                    story += "\n"
                }
                for (along, high, size) in SeabedShoal.slim {
                    let q = f.p + (a * along + SIMD3(0, high, 0)) * f.long
                    let over = q.y - height(q.x, q.z) - size * f.long
                    hunterRock = min(hunterRock, gap(q).far - size * f.long); hunterFloor = min(hunterFloor, over)
                }
                hunterFast = max(hunterFast, f.speed)
            }
            for (i, f) in fish.enumerated() where f.kind == 0 {
                tetraFast = max(tetraFast, f.speed)
                let a = f.ahead
                for x in [Float(0.5), 0, -0.5] { let q = f.p + a * (x * f.long); small = min(small, gap(q).far); smallFloor = min(smallFloor, q.y - height(q.x, q.z)) }
                mean += f.speed; tally += 1
                if schools[f.school].rest > 0 { still += f.speed; stills += 1 }
                hop = max(hop, simd_distance(f.p, before[i].p) / Float(SeabedShoal.tick))
            }
            for (n, i) in big.enumerated() where fish[i].caught < 2 && i != hunt.fish {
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
                for j in big[(n + 1)...] where fish[j].caught < 2 && j != hunt.fish { pair = min(pair, simd_distance(f.p, fish[j].p) / (0.5 * (l + fish[j].long))) }
                for o in fish where o.kind == 0 {       // (1: on the surface of the rounded shape the reef fish and its fins fill)
                    let d = (o.p - f.p) / l, e = SIMD3(simd_dot(d, a) / 0.52, simd_dot(d, up) / 0.40, simd_dot(d, side) / 0.12)
                    if simd_length(d) < 1 { tetra = min(tetra, simd_length(e)) }
                }
            }
        }
        if !worst.isEmpty { print(worst) }
        print(String(format: "%d lines (", lines.count) + lines.map { String(format: "x %.2f z %.2f hook %.2f m down", $0.x, $0.z, $0.deep) }.joined(separator: "; ")
              + String(format: "); %d nibbles, %d catches; a free reef fish's outline to a line %.3f m; surface %.2f, eye %.2f", nibbles, catches, lineGap, surface, eye))
        if hunt.fish >= 0 {
            print(String(format: "hunter: %d strikes, %d kills, %d eaten and not yet back; its shape to rock or coral %.3f m, to floor or plant %.3f m; fastest %.2f m/s; the fastest tetra %.2f m/s", hunt.strikes, hunt.kills, hunt.eaten.count, hunterRock, hunterFloor, hunterFast, tetraFast))
            print(story, terminator: "")
        }
        print(crabs.report)
        print(horses.report)
        let homes = schools.filter { $0.home != nil }.count
        print(String(format: "tetras: nose, middle and tail to rock or coral %.3f m, to floor or plant %.3f m; mean speed %.3f m/s, in a shoal that is staying %.3f, in one on its way %.3f", small, smallFloor, mean / max(tally, 1), still / max(stills, 1), (mean - still) / max(tally - stills, 1)))
        return String(format: "%d fish, %d reef fish, %d anemone homes; outline to rock or coral %.3f m, to floor or plant %.3f m; two reef fish %.2f lengths; tetra to reef fish %.2f (1: touching); nearest the eye %.2f m; fastest %.2f m/s, moved %.2f m/s",
                      fish.count, big.count, homes, solid, floor, pair, tetra, eyeZ, fast, hop)
    }

    /// One of each kind in a row before the eye, side on, so many metres off (FLOW_FISH_SHOW; FLOW_FISH_YAW turns them).
    static let show = Float(ProcessInfo.processInfo.environment["FLOW_FISH_SHOW"] ?? "")
    func specimens(at z: Float, time: Double) {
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
        // (FLOW_FISH_ONLY=10: a crab alone, standing in the water; FLOW_CRAB_FEED=1 feeding, FLOW_CRAB_TILT tips it towards the eye)
        if only == 10 { crabs.specimen(at: SIMD3(0, eye - 0.04, z), yaw: yaw, time: time) } else { crabs.crabs = []; crabs.settle() }
        // (FLOW_FISH_ONLY=11: a sea horse alone; FLOW_HORSE_HELD=1 with its tail wound as if round a stipe, FLOW_HORSE_SEED its colours)
        if only == 11 { horses.specimen(at: SIMD3(0, eye - 0.09, z), yaw: yaw, time: time) } else { horses.horses = []; horses.settle() }
        was = fish; was2 = fish; clock = time
        write(at: time)
    }
}
