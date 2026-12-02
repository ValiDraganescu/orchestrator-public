import Metal
import Foundation

// The Lenia wallpaper: Bert Chan's continuous cellular automaton (chakazul.github.io/lenia.html).
// A grid of cells with values 0...1; every step each cell looks at a ring-shaped neighbourhood
// and grows or decays depending on how full the rings are. Each rule has its own creatures,
// patterns that hold together and swim or spin; the world holds one kind (LeniaSpecies.swift)
// and wraps at the edges.
//
// Unlike the particle wallpapers this one has a state: two small textures, stepped on the GPU
// a fixed number of times a second and drawn enlarged, blended between the last two steps.

let leniaShaderSource = """

struct LeniaSim { float2 inv; uint taps; float dt; float mu; float sigma; uint gn; };

// One step. `K` holds the rings' taps as (dx, dy, weight): neighbours are read two at a time
// through the linear filter, so the 529 cells of a radius-13 neighbourhood cost about 270 reads.
fragment float4 leniaStep(BlitOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                          constant LeniaSim &P [[buffer(0)]], constant float4 *K [[buffer(1)]],
                          constant float4 *C [[buffer(2)]]) {
    constexpr sampler s(filter::linear, address::repeat);
    float2 c = in.pos.xy * P.inv;
    float u = 0.0;
    for (uint i = 0; i < P.taps; i++) {
        float4 k = K[i];
        u += k.z * src.sample(s, c + k.xy * P.inv, level(0)).r;
    }
    float a = src.sample(s, c, level(0)).r;
    float d = (u - P.mu) / P.sigma;
    float q = max(0.0, 1.0 - d * d / 9.0);
    float g = (P.gn == 2u ? exp(-0.5 * d * d) : q * q * q * q) * 2.0 - 1.0;      // the growth curve: a bell around mu
    a = clamp(a + P.dt * g, 0.0, 1.0);
    // overgrown clumps are faded out: C holds up to 8 discs (x, y, radius) in cells
    for (int i = 0; i < 8; i++) {
        if (C[i].z <= 0.0) continue;
        float2 d = abs(in.pos.xy - C[i].xy);
        d = min(d, 1.0 / P.inv - d);                       // the world wraps
        a *= mix(0.90, 1.0, smoothstep(C[i].z * 0.7, C[i].z, length(d)));
    }
    return float4(a, u, 0.0, 1.0);
}

struct LeniaView { float2 size; float frac; float mu; };

// A smooth (cubic B-spline) read of the small grid, so the enlarged cells show no squares.
static float2 leniaRead(texture2d<float> t, float2 uv, float2 size) {
    constexpr sampler s(filter::linear, address::repeat);
    float2 st = uv * size - 0.5;
    float2 i = floor(st), f = st - i;
    float2 w0 = (1.0 - f) * (1.0 - f) * (1.0 - f) / 6.0;
    float2 w1 = (3.0 * f * f * f - 6.0 * f * f + 4.0) / 6.0;
    float2 w3 = f * f * f / 6.0;
    float2 w2 = 1.0 - w0 - w1 - w3;
    float2 g0 = w0 + w1, g1 = w2 + w3;
    float2 p0 = (i + w1 / g0 - 0.5) / size, p1 = (i + w3 / g1 + 1.5) / size;
    return g0.y * (g0.x * t.sample(s, float2(p0.x, p0.y)).rg + g1.x * t.sample(s, float2(p1.x, p0.y)).rg)
         + g1.y * (g0.x * t.sample(s, float2(p0.x, p1.y)).rg + g1.x * t.sample(s, float2(p1.x, p1.y)).rg);
}

fragment float4 leniaView(BlitOut in [[stage_in]], texture2d<float> prev [[texture(0)]],
                          texture2d<float> cur [[texture(1)]], constant LeniaView &V [[buffer(0)]]) {
    float2 v = mix(leniaRead(prev, in.uv, V.size), leniaRead(cur, in.uv, V.size), V.frac);
    float a = v.x, u = v.y;      // the cell's value, and how full its neighbourhood is

    float3 col = float3(0.004, 0.005, 0.016);
    // the water around a creature: a wide violet glow, and a teal rim where growth happens
    col += float3(0.10, 0.05, 0.30) * smoothstep(0.0, 1.7 * V.mu, u) * 0.55;
    float rw = 0.3 * V.mu;
    float rim = exp(-(u - V.mu) * (u - V.mu) / (2.0 * rw * rw));
    col += float3(0.02, 0.22, 0.34) * rim * 0.55;
    // the body, from indigo through magenta and peach to white
    float3 body = mix(float3(0.16, 0.10, 0.55), float3(0.62, 0.22, 0.86), smoothstep(0.05, 0.35, a));
    body = mix(body, float3(1.00, 0.50, 0.58), smoothstep(0.35, 0.65, a));
    body = mix(body, float3(1.00, 0.86, 0.70), smoothstep(0.65, 0.92, a));
    body = mix(body, float3(1.00, 0.98, 0.94), smoothstep(0.92, 1.0, a));
    col = mix(col, body, smoothstep(0.02, 0.30, a));
    return float4(col, 1.0);
}
"""

/// One kind of creature and the rule it lives under.
struct LeniaSpecies {
    let name: String, latin: String
    let R: Int               // the neighbourhood's radius in cells
    let T: Float             // steps per unit of time
    let b: [Float]           // the height of each ring of the neighbourhood, from the centre out
    let mu: Float, sigma: Float      // growth is greatest when the neighbourhood is `mu` full
    let kn: Int, gn: Int     // the shapes of the ring and of the growth curve (1 polynomial, 2 exponential)
    let w: Int, h: Int
    let mass: Float          // the sum of a settled creature's cells
    let hex: String

    var size: Int { max(w, h) }
    func cell(_ row: Int, _ col: Int, in bytes: [UInt8]) -> Float { Float(bytes[row * w + col]) / 255 }
    var bytes: [UInt8] {
        let u = Array(hex.utf8)
        func v(_ c: UInt8) -> UInt8 { c < 58 ? c - 48 : c - 87 }
        return (0..<(w * h)).map { v(u[$0 * 2]) << 4 | v(u[$0 * 2 + 1]) }
    }

    /// The neighbourhood as taps for the linear filter: (dx, dy, weight, 0), weights summing to 1.
    var kernel: [SIMD4<Float>] {
        var taps: [SIMD4<Float>] = []
        for dy in -R...R {
            var row: [(Float, Float)] = []
            for dx in -R...R {
                let r = (Float(dx * dx + dy * dy)).squareRoot() / Float(R)
                guard r > 0, r < 1 else { continue }
                let br = r * Float(b.count)
                let ring = min(Int(br), b.count - 1)
                let f = br - Float(Int(br))
                let core = kn == 2 ? (f > 0 && f < 1 ? exp(4 - 1 / (f * (1 - f))) : 0) : pow(4 * f * (1 - f), 4)
                let wgt = b[ring] * core
                if wgt > 0 { row.append((Float(dx), wgt)) }
            }
            var i = 0
            while i < row.count {
                if i + 1 < row.count, row[i + 1].0 == row[i].0 + 1 {
                    let wgt = row[i].1 + row[i + 1].1
                    taps.append(SIMD4(row[i].0 + row[i + 1].1 / wgt, Float(dy), wgt, 0))
                    i += 2
                } else {
                    taps.append(SIMD4(row[i].0, Float(dy), row[i].1, 0))
                    i += 1
                }
            }
        }
        let sum = taps.reduce(Float(0)) { $0 + $1.z }
        return taps.map { SIMD4($0.x, $0.y, $0.z / sum, 0) }
    }
}

struct LeniaSim { var inv: SIMD2<Float>; var taps: UInt32; var dt: Float; var mu: Float; var sigma: Float; var gn: UInt32 }
struct LeniaView { var size: SIMD2<Float>; var frac: Float; var mu: Float }

/// One world, for one screen size.
final class Lenia {
    let species: LeniaSpecies
    let cells: [UInt8]
    let rate: Double                 // steps a second
    let w: Int, h: Int
    let tex: [MTLTexture]
    let kernel: MTLBuffer
    let taps: Int
    var cur = 0                      // which texture holds the newest state
    var done: Int?                   // the last step taken, counted from the wallpaper's start
    var lastCheck = 0.0
    var culls: [(disc: SIMD4<Float>, until: Double)] = []     // clumps being faded out
    func cullDiscs(at time: Double) -> [SIMD4<Float>] {
        culls.removeAll { $0.until < time || $0.until > time + 10 }
        return (0..<8).map { $0 < culls.count ? culls[$0].disc : SIMD4<Float>(0, 0, 0, 0) }
    }
    /// How many creatures the world should hold: the number chosen in the menu, or as many as fit.
    var target: Int { max(1, min(gliderCount, w * h / ((species.size + 34) * (species.size + 34)))) }

    init?(device: MTLDevice, aspect: Double, species: LeniaSpecies) {
        self.species = species
        cells = species.bytes
        rate = 24 * Double(species.T) / 10
        // the grid is as fine as the rule's radius asks, so every kind's neighbourhood is the same size on screen
        let base = 216 * species.R / 13
        // ... and finer still, up to three times, when more creatures are asked for than have room:
        // they get smaller, and stepping the larger grid costs more
        let room = Double(base) * Double(base) * aspect / Double((species.size + 80) * (species.size + 80))
        let finer = min(3, max(1, (Double(gliderCount) / room).squareRoot()))
        h = Int((Double(base) * finer).rounded())
        w = max(64, Int((Double(h) * aspect).rounded()))
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        let k = species.kernel
        guard let a = device.makeTexture(descriptor: td), let b = device.makeTexture(descriptor: td),
              let kb = device.makeBuffer(bytes: k, length: k.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared) else { return nil }
        tex = [a, b]
        kernel = kb
        taps = k.count
        seed()
    }

    /// Empties the world and drops in creatures at scattered places, each heading its own way.
    func seed() {
        let zero = [Float16](repeating: 0, count: w * h * 2)
        for t in tex { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: zero, bytesPerRow: w * 4) }
        let n = target, sz = species.size
        let cols = max(1, Int((Double(n) * Double(w) / Double(h)).squareRoot().rounded()))
        let rws = max(1, (n + cols - 1) / cols)
        let cw = w / cols, ch = h / rws
        guard cw >= sz + 2, ch >= sz + 2 else { stamp(x: (w - sz) / 2, y: (h - sz) / 2); return }
        var placed = 0
        for j in 0..<rws { for i in 0..<cols where placed < n {
            stamp(x: i * cw + Int.random(in: 0...(cw - sz - 1)), y: j * ch + Int.random(in: 0...(ch - sz - 1)))
            placed += 1
        } }
        if leniaSoup { for _ in 0..<max(2, n / 2) { splash() } }
        seeded = nil
    }

    var seeded: Double?              // when the soup was last started
    /// Soup: a patch of random matter, for the rule to make of it what it will.
    func splash() {
        let side = species.R * 3
        guard w > side, h > side else { return }
        var out = [Float16](repeating: 0, count: side * side * 2)
        let grain = 4                                    // blocks of cells share a value: finer noise just dies
        var block = [Float](repeating: 0, count: (side / grain + 1) * (side / grain + 1))
        for i in block.indices { block[i] = Float.random(in: 0...1) }
        for r in 0..<side { for c in 0..<side {
            let dx = Float(c) - Float(side) / 2, dy = Float(r) - Float(side) / 2
            if dx * dx + dy * dy < Float(side * side) / 4 { out[(r * side + c) * 2] = Float16(block[(r / grain) * (side / grain + 1) + c / grain]) }
        } }
        let px = Int.random(in: 0...(w - side)), py = Int.random(in: 0...(h - side))
        for t in tex { t.replace(region: MTLRegionMake2D(px, py, side, side), mipmapLevel: 0, withBytes: out, bytesPerRow: side * 4) }
    }

    /// Writes one creature into the world, turned or mirrored one of eight ways.
    func stamp(x: Int, y: Int) {
        let o = Int.random(in: 0..<8)
        let turned = o & 1 != 0
        let ow = turned ? species.h : species.w, oh = turned ? species.w : species.h
        var out = [Float16](repeating: 0, count: ow * oh * 2)
        for r in 0..<oh { for c in 0..<ow {
            var (sr, sc) = turned ? (c, r) : (r, c)
            if o & 2 != 0 { sr = species.h - 1 - sr }
            if o & 4 != 0 { sc = species.w - 1 - sc }
            out[(r * ow + c) * 2] = Float16(species.cell(sr, sc, in: cells))
        } }
        let px = min(max(0, x), w - ow), py = min(max(0, y), h - oh)
        for t in tex { t.replace(region: MTLRegionMake2D(px, py, ow, oh), mipmapLevel: 0, withBytes: out, bytesPerRow: ow * 4) }
    }

    /// Looks at the world once a second. Creatures that collide die, or grow into a tangle that
    /// would fill the screen: a clump much heavier than two creatures is faded out, when too
    /// few are left a new one is dropped into an empty patch, and a world that has filled up
    /// all the same is started again.
    func census(of t: MTLTexture, time: Double) {
        var state = [Float16](repeating: 0, count: w * h * 2)
        t.getBytes(&state, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let bw = w / 8, bh = h / 8
        var blocks = [Float](repeating: 0, count: bw * bh)
        var mass: Float = 0
        for y in 0..<(bh * 8) { for x in 0..<(bw * 8) {
            let v = Float(state[(y * w + x) * 2])
            if v > 0 { blocks[(y / 8) * bw + x / 8] += v; mass += v }
        } }
        // sums over every window of n x n blocks, by a running table
        var table = [Float](repeating: 0, count: (bw + 1) * (bh + 1))
        for y in 0..<bh { for x in 0..<bw {
            table[(y + 1) * (bw + 1) + x + 1] = blocks[y * bw + x] + table[y * (bw + 1) + x + 1] + table[(y + 1) * (bw + 1) + x] - table[y * (bw + 1) + x]
        } }
        func window(_ bx: Int, _ by: Int, _ n: Int) -> Float {
            table[(by + n) * (bw + 1) + bx + n] - table[by * (bw + 1) + bx + n] - table[(by + n) * (bw + 1) + bx] + table[by * (bw + 1) + bx]
        }
        let sz = species.size
        let en = (sz + 28 + 7) / 8                        // an empty patch: room for a creature and a margin
        var empty: [(Int, Int)] = []
        if bw >= en, bh >= en {
            for by in 0...(bh - en) { for bx in 0...(bw - en) where window(bx, by, en) < 0.01 {
                empty.append((bx * 8 + (en * 8 - sz) / 2, by * 8 + (en * 8 - sz) / 2))
            } }
        }
        let hn = (sz * 2 + 7) / 8                         // a patch that two creatures fill
        var heavy: [(Float, Int, Int)] = []
        if bw >= hn, bh >= hn {
            for by in 0...(bh - hn) { for bx in 0...(bw - hn) {
                let m = window(bx, by, hn)
                if m > 2.3 * species.mass { heavy.append((m, bx * 8 + hn * 4, by * 8 + hn * 4)) }
            } }
        }
        heavy.sort { $0.0 > $1.0 }
        let reach = Float(sz) * 1.7
        var discs: [SIMD4<Float>] = []
        for (_, x, y) in heavy where discs.count < 8 {
            if discs.allSatisfy({ abs($0.x - Float(x)) > reach || abs($0.y - Float(y)) > reach }) { discs.append(SIMD4(Float(x), Float(y), reach, 0)) }
        }
        let count = Int((mass / species.mass).rounded())
        let crowded = mass > 3 * Float(target + 2) * species.mass || mass.isNaN
        if ProcessInfo.processInfo.environment["FLOW_LENIA_LOG"] != nil { print("L", count, discs.count, crowded ? 1 : 0, target) }
        if leniaSoup {
            // the soup is left alone; it is started again when it has died out, and every five minutes
            DispatchQueue.main.async { [self] in
                if seeded == nil { seeded = time }
                if mass < 0.3 * species.mass || mass.isNaN || time - (seeded ?? time) > 300 || time < (seeded ?? time) { seed() }
            }
            return
        }
        DispatchQueue.main.async { [self] in
            if crowded { culls = []; seed(); return }
            culls = (discs.map { ($0, time + 1.6) } + culls).prefix(8).map { $0 }
            // short of the number: new ones into empty patches, the more the further short, each away from the others
            var spots: [(Int, Int)] = []
            let apart = sz + 40
            for _ in 0..<min(max(0, target - count), max(1, target / 8)) {
                guard let spot = empty.filter({ e in spots.allSatisfy { abs($0.0 - e.0) > apart || abs($0.1 - e.1) > apart } }).randomElement() else { break }
                spots.append(spot)
                stamp(x: spot.0, y: spot.1)
            }
        }
    }
}
