# Makes the Sea Floor's plants: the seagrasses of the sand and the seaweeds of the rocks.
#   plant0  turtle grass (Thalassia testudinum): short strap blades, a few to a shoot
#   plant1  neptune grass (Posidonia oceanica): long ribbons in bundles, arching over
#   plant2  feather seaweed (Caulerpa taxifolia): upright green feathers
#   plant3  sargassum: wiry stems with leaflets and little floats
#   plant4  a red seaweed (Gracilaria): a forking bush of fine branches
#   plant5  cactus seaweed (Halimeda): chains of chalky green discs
#   plant6  peacock's tail (Padina): banded fans rolled in at the rim
#   plant7  giant kelp (Macrocystis pyrifera): a holdfast, long stipes, and along each a row of blades, each on its float
# each as plantN.mesh (near), plantN_far.mesh, plantN_tiny.mesh and plantN_speck.mesh, in the layout of the soft
# animals (make_soft.py): position, normal, anchor (where the part is rooted), along (0 root ... 1 tip),
# phase (the part's own number), tissue (where on the part: see each plant).
# Every plant is centred, stands on y = 0 and reaches about 1 from its centre sideways (the kelp: 3 tall, and narrow).
import sys, struct, math, numpy as np
out = sys.argv[1]
UP = np.array([0.0, 1.0, 0.0])

def unit(v): return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-12)

class Model:
    def __init__(self): self.V = []; self.I = []; self.n = 0
    def add(self, P, I, anchor, along, phase, tissue, N=None):
        P = np.asarray(P, float); I = np.asarray(I, np.int64).reshape(-1, 3); n = len(P)
        if N is None:
            N = np.zeros_like(P); fn = np.cross(P[I[:, 1]] - P[I[:, 0]], P[I[:, 2]] - P[I[:, 0]])
            for k in range(3): np.add.at(N, I[:, k], fn)
            N = unit(N)
        col = lambda v: np.broadcast_to(np.asarray(v, float), (n,)).reshape(n, 1)
        self.V.append(np.hstack([P, N, np.broadcast_to(np.asarray(anchor, float), (n, 3)), col(along), col(phase), col(tissue)]))
        self.I.append(I + self.n); self.n += n
    def write(self, name):
        V = np.vstack(self.V).astype('<f4'); I = np.vstack(self.I)
        with open(f'{out}/{name}', 'wb') as f:
            f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
        print(f'  {name}: {len(I)} triangles, height {V[:, 1].max():.2f}, reach {np.hypot(V[:, 0], V[:, 2]).max():.2f}')
        return float(V[:, 1].max())

def strip(C, W, F, tilt=0.45, mid=False):
    """A ribbon along the points C, half as wide as W to each side, facing F. Returns points, normals, triangles, and across (-1 ... 1)."""
    K = len(C); Wn = unit(W)
    if mid:
        P = np.vstack([C - W, C, C + W]); N = np.vstack([unit(F - tilt * Wn), F, unit(F + tilt * Wn)])
        I = []
        for k in range(K - 1):
            for a in (0, K): I += [(a + k, a + K + k, a + K + k + 1), (a + k, a + K + k + 1, a + k + 1)]
        return P, N, np.array(I), np.r_[-np.ones(K), np.zeros(K), np.ones(K)]
    P = np.vstack([C - W, C + W]); N = np.vstack([unit(F - tilt * Wn), unit(F + tilt * Wn)])
    I = [t for k in range(K - 1) for t in ((k, K + k, K + k + 1), (k, K + k + 1, k + 1))]
    return P, N, np.array(I), np.r_[-np.ones(K), np.ones(K)]

def blade(m, root, az, length, width, lean, curl, twist, phase, S, shape):
    """One grass blade from `root`, leaning towards `az`, bending further over towards its tip. S: where along it the points are."""
    h = np.array([math.cos(az), 0, math.sin(az)]); w0 = np.array([-math.sin(az), 0, math.cos(az)])
    theta = lean + curl * S ** 1.6
    T = np.cos(theta)[:, None] * UP + np.sin(theta)[:, None] * h
    C = np.zeros((len(S), 3)); C[0] = root
    for k in range(1, len(S)): C[k] = C[k - 1] + (S[k] - S[k - 1]) * length * 0.5 * (T[k] + T[k - 1])
    tau = twist * S
    Wd = np.cos(tau)[:, None] * w0 + np.sin(tau)[:, None] * np.cross(T, w0)
    F = unit(np.cross(Wd, T))
    P, N, I, across = strip(C, Wd * (0.5 * width * shape(S))[:, None], F)
    m.add(P, I, root, np.r_[S, S], phase, across, N)

def tube(C, r, sides):
    K = len(C); T = unit(np.gradient(C, axis=0)); a = 2 * math.pi * np.arange(sides) / sides
    u = np.cross(T[0], [0.31, 0.77, 0.55]); P = []
    for k in range(K):
        u = unit(u - T[k] * np.dot(u, T[k])); v = np.cross(T[k], u)
        P.append(C[k] + r[k] * (np.cos(a)[:, None] * u + np.sin(a)[:, None] * v))
    I = []
    for k in range(K - 1):
        for j in range(sides):
            p, q = k * sides + j, k * sides + (j + 1) % sides
            I += [(p, q, q + sides), (p, q + sides, p + sides)]
    return np.vstack(P), np.array(I), np.repeat(np.arange(K), sides)

def ball(c, r, fine):
    if fine:
        t = (1 + 5 ** 0.5) / 2
        P = unit(np.array([(-1, t, 0), (1, t, 0), (-1, -t, 0), (1, -t, 0), (0, -1, t), (0, 1, t), (0, -1, -t), (0, 1, -t), (t, 0, -1), (t, 0, 1), (-t, 0, -1), (-t, 0, 1)], float))
        I = [(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
             (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)]
    else:
        P = np.array([(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)], float)
        I = [(0, 2, 4), (4, 2, 1), (1, 2, 5), (5, 2, 0), (4, 3, 0), (1, 3, 4), (5, 3, 1), (0, 3, 5)]
    return c + r * P, np.array(I), P

# The four versions: how many of the parts are kept, how much wider each then is, how finely it is cut.
LODS = [('', 1.0, 1.0, 0), ('_far', 0.6, 1.45, 1), ('_tiny', 0.25, 2.4, 2), ('_speck', 0.08, 4.6, 3)]

def grass(n, shoots, per, length, width, lean, curl, cuts, spread):
    heights = []
    rng = np.random.default_rng(100 + n)
    blades = []
    for s in range(shoots):
        r = 0.92 * math.sqrt((s + 0.5) / shoots); a = s * 2.399963 + rng.uniform(-0.3, 0.3)
        root = np.array([r * math.cos(a) + rng.uniform(-0.05, 0.05), 0, r * math.sin(a) + rng.uniform(-0.05, 0.05)])
        az0 = rng.uniform(0, 2 * math.pi); age = rng.uniform(0, 1)
        for b in range(per if rng.uniform() > 0.3 else per - 1):
            inner = b / max(per - 1, 1)                      # the young blades stand in the middle of the shoot, shorter and straighter
            blades.append((root + np.array([rng.normal(), 0, rng.normal()]) * 0.012, az0 + rng.uniform(-1, 1) * spread + (b % 2) * math.pi,
                           length * rng.uniform(0.7, 1.15) * (1 - 0.45 * inner * inner), width * rng.uniform(0.85, 1.15),
                           lean * rng.uniform(0.3, 1.6) * (1 - 0.5 * inner), curl * rng.uniform(0.4, 1.5), rng.uniform(-0.9, 0.9),
                           (rng.uniform() * 0.5 + 0.5 * (1 - inner) * age)))
    order = rng.permutation(len(blades))
    for tag, keep, fat, lod in LODS:
        m = Model()
        K = cuts[lod]
        S = np.r_[np.linspace(0, 0.86, K), [0.95, 1.0]] if lod == 0 else np.linspace(0, 1, K + 1)
        shape = (lambda s: np.where(s < 0.86, 0.85 + 0.15 * np.minimum(s / 0.2, 1), np.sqrt(np.maximum(1 - ((s - 0.86) / 0.145) ** 2, 0.0)) * 0.94 + 0.06)) if lod == 0 \
            else (lambda s: 1 - 0.55 * s ** 3)
        for i in order[:max(6, int(len(blades) * keep))]:
            b = blades[i]
            blade(m, b[0], b[1], b[2], b[3] * fat, b[4], b[5], b[6] if lod < 2 else 0, b[7], S, shape)
        heights.append(m.write(f'plant{n}{tag}.mesh'))
    return heights[0]

def feather(n):
    rng = np.random.default_rng(100 + n)
    fronds = []
    for s in range(58):
        r = 0.88 * math.sqrt((s + 0.5) / 58); a = s * 2.399963
        fronds.append((np.array([r * math.cos(a), 0, r * math.sin(a)]) + np.array([rng.normal(), 0, rng.normal()]) * 0.05, rng.uniform(0, 2 * math.pi),
                       rng.uniform(0.40, 0.85), rng.uniform(0.05, 0.35), rng.uniform(0.3, 1.0), rng.uniform(0, 1), rng.uniform(0, 2 * math.pi)))
    order = rng.permutation(len(fronds)); top = 0
    for tag, keep, fat, lod in LODS:
        m = Model()
        for i in order[:max(4, int(len(fronds) * [1, 1, 0.6, 0.25][lod]))]:
            root, az, length, lean, curl, phase, face = fronds[i]
            h = np.array([math.cos(az), 0, math.sin(az)]); w0 = np.array([math.cos(face), 0, math.sin(face)])
            w0 = unit(w0 - h * np.dot(w0, h) * 0.6)
            pairs = [22, 0, 0, 0][lod]; K = [12, 5, 3, 2][lod]
            S = np.linspace(0, 1, K)
            theta = lean + curl * S ** 1.6
            T = np.cos(theta)[:, None] * UP + np.sin(theta)[:, None] * h
            C = np.zeros((K, 3)); C[0] = root
            for k in range(1, K): C[k] = C[k - 1] + (S[k] - S[k - 1]) * length * 0.5 * (T[k] + T[k - 1])
            Wd = unit(w0 - T * (T @ w0)[:, None]); F = unit(np.cross(Wd, T))
            half = 0.052 * (0.8 + 0.4 * phase)             # how far the side leaflets reach
            if lod == 0:
                P, N, I, _ = strip(C, Wd * 0.006, F)       # the midrib
                m.add(P, I, root, np.r_[S, S], phase, 0.0, N)
                # the leaflets: opposite pairs, sickle-shaped, sweeping up towards the tip
                for p in range(pairs):
                    s = 0.10 + 0.88 * (p + 0.5) / pairs; k = min(int(s * (K - 1)), K - 2); f = s * (K - 1) - k
                    c = C[k] * (1 - f) + C[k + 1] * f; t = unit(T[k] * (1 - f) + T[k + 1] * f); w = unit(Wd[k] * (1 - f) + Wd[k + 1] * f); fn = np.cross(w, t)
                    reach = half * min(1.0, (1.02 - s) / 0.12) * min(1.0, 0.4 + s / 0.15)
                    thick = 0.42 * 0.88 * length / pairs
                    for side in (-1, 1):
                        d = side * w
                        a0 = c - t * thick; a1 = c + t * thick
                        mid = c + d * reach * 0.55 + t * reach * 0.22; tip = c + d * reach + t * reach * 0.62
                        P = np.array([a0, a1, mid - t * thick * 0.8, mid + t * thick * 0.8, tip])
                        m.add(P, [(0, 2, 1), (1, 2, 3), (2, 4, 3)], root, s, phase, [0.05, 0.05, 0.55, 0.55, 1.0], np.broadcast_to(fn, (5, 3)))
            else:
                prof = np.minimum(1.0, (1.03 - S) / 0.15) * np.minimum(1.0, 0.35 + S / 0.15)
                P, N, I, _ = strip(C, Wd * (half * [1, 1.0, 1.5, 2.6][lod] * prof)[:, None], F, tilt=0.2)
                m.add(P, I, root, np.r_[S, S], phase, 0.6, N)
        h = m.write(f'plant{n}{tag}.mesh')
        if lod == 0: top = h
    return top

def sargassum(n):
    rng = np.random.default_rng(100 + n)
    stems = []          # each: centre line, radius, its number
    def grow(start, d, length, K, sid, wander):
        C = [np.array(start, float)]; d = unit(np.array(d, float))
        for k in range(K):
            d = unit(d + rng.normal(size=3) * wander + UP * 0.05)
            C.append(C[-1] + d * length / K)
        return np.array(C)
    for s in range(8):
        a = s * 2 * math.pi / 8 + rng.uniform(-0.3, 0.3); tilt = rng.uniform(0.15, 0.55)
        d = np.array([math.sin(tilt) * math.cos(a), math.cos(tilt), math.sin(tilt) * math.sin(a)])
        length = rng.uniform(1.1, 1.9)
        C = grow(np.array([math.cos(a), 0, math.sin(a)]) * 0.04, d, length, 16, s, 0.17)
        stems.append((C, 0.011, s / 8))
        for b in range(int(rng.integers(2, 5))):          # side shoots
            k = int(rng.integers(3, 12)); a2 = rng.uniform(0, 2 * math.pi)
            side = unit(unit(C[k + 1] - C[k]) * 0.6 + np.array([math.cos(a2), 0.3, math.sin(a2)]))
            stems.append((grow(C[k], side, length * rng.uniform(0.25, 0.5), 8, s, 0.20), 0.007, s / 8))
    far = max(np.linalg.norm(C[-1]) for C, _, _ in stems)
    leaves = []; floats = []
    for C, r, phase in stems:
        K = len(C); step = 0
        for k in range(1, K):
            for j in range(1 if k % 3 == 0 else 2):
                f = rng.uniform(); c = C[k - 1] * (1 - f) + C[k] * f; t = unit(C[k] - C[k - 1])
                a = step * 2.4 + rng.uniform(-0.4, 0.4); step += 1
                u = unit(np.cross(t, [0.3, 0.8, 0.5])); v = np.cross(t, u)
                o = math.cos(a) * u + math.sin(a) * v
                d = unit(o * rng.uniform(0.7, 1.0) + t * rng.uniform(0.3, 0.8))
                leaves.append((c, d, np.cross(d, unit(np.cross(d, t) + rng.normal(size=3) * 0.3)), rng.uniform(0.11, 0.21), rng.uniform(0.034, 0.05), phase, rng.uniform(-1.2, 1.2)))
                if rng.uniform() < 0.42:
                    fd = unit(o * 0.6 + t * 0.5 + rng.normal(size=3) * 0.3)
                    floats.append((c, fd, rng.uniform(0.04, 0.07), rng.uniform(0.020, 0.028), phase))
    lo = rng.permutation(len(leaves)); fo = rng.permutation(len(floats)); top = 0
    for tag, keep, fat, lod in LODS:
        m = Model()
        for C, r, phase in stems:
            if lod == 3 and r < 0.01: continue
            Cs = C[::[1, 2, 4, 8][lod]]
            if lod < 2:
                P, I, ring = tube(Cs, np.full(len(Cs), r * fat), [5, 3][lod])
                m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, -1.0)
            else:
                T = unit(np.gradient(Cs, axis=0)); W = unit(np.cross(T, [0.3, 0.1, 0.9]))
                P, N, I, _ = strip(Cs, W * r * fat, unit(np.cross(W, T)))
                m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, -1.0, N)
        for i in lo[:int(len(leaves) * keep)]:
            c, d, side, length, width, phase, bend = leaves[i]
            side = unit(side - d * np.dot(side, d)); fn = np.cross(side, d)
            S = np.linspace(0, 1, [4, 3, 3, 2][lod])
            C = c + np.outer(S * length, d) + np.outer(S * S * length * 0.25 * bend, fn)
            if lod == 3: prof = np.array([0.7, 0.7])
            else: prof = np.maximum(np.sin(np.pi * (0.06 + 0.94 * S)) ** 0.75, 0.04) * (1 + (0.10 * np.cos(S * 19) if lod == 0 else 0))        # a toothed, wavy edge
            F = np.broadcast_to(fn, (len(S), 3))
            P, N, I, across = strip(C, np.outer(prof * 0.5 * width * fat, side), F, tilt=0.3, mid=lod == 0)
            m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, np.abs(across) * 0.9 + 0.05, N)
        if lod < 3:
            for i in fo[:int(len(floats) * keep)]:
                c, d, stalk, r, phase = floats[i]
                centre = c + d * (stalk + r)
                P, I, N = ball(centre, r * (1 + 0.5 * (fat - 1)), False)
                m.add(P, I, 0, np.linalg.norm(centre) / far, phase, 2.0, N)
        h = m.write(f'plant{n}{tag}.mesh')
        if lod == 0: top = h
    return top

def red(n):
    rng = np.random.default_rng(100 + n)
    segs = []        # start, end, radius at each, level, its bush
    def fork(p, d, length, r, level, phase):
        d = unit(d + rng.normal(size=3) * 0.12 + UP * 0.06)
        q = p + d * length
        segs.append((p, q, r, r * 0.82, level, phase))
        if level >= 6 or (level > 2 and rng.uniform() < 0.12): return
        u = unit(np.cross(d, rng.normal(size=3)))
        spread = rng.uniform(0.28, 0.50)
        for sgn in (-1, 1):
            fork(q, unit(d + sgn * u * spread), length * rng.uniform(0.70, 0.88), r * 0.82, level + 1, phase)
    for s in range(6):
        a = s * 2 * math.pi / 6 + rng.uniform(-0.4, 0.4); tilt = rng.uniform(0.25, 0.8)
        fork(np.zeros(3), np.array([math.sin(tilt) * math.cos(a), math.cos(tilt), math.sin(tilt) * math.sin(a)]), rng.uniform(0.26, 0.34), 0.023, 0, s / 6)
    far = max(np.linalg.norm(s[1]) for s in segs); top = 0
    for tag, keep, fat, lod in LODS:
        m = Model(); deepest = [6, 5, 3, 2][lod]; sides = [4, 3, 3, 2][lod]
        for p, q, r0, r1, level, phase in segs:
            if level > deepest: continue
            last = level == deepest or r1 < 0.0065
            C = np.array([p, q]); R = np.array([r0, r1 * (0.55 if last else 1)]) * fat
            if sides > 2:
                P, I, ring = tube(C, R, sides)
                tipi = len(P); P = np.vstack([P, q + unit(q - p) * R[1] * 1.2])
                I = np.vstack([I, [(sides + j, sides + (j + 1) % sides, tipi) for j in range(sides)]])
                m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, np.r_[np.repeat([level, level + 1], sides), level + 1] / 7.0)
            else:
                t = unit(q - p); w = unit(np.cross(t, [0.3, 0.2, 0.9]))
                P, N, I, _ = strip(C, w * R[:, None], np.broadcast_to(np.cross(w, t), (2, 3)))
                m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, np.array([level, level + 1, level, level + 1]) / 7.0, N)
        h = m.write(f'plant{n}{tag}.mesh')
        if lod == 0: top = h
    return top

def halimeda(n):
    rng = np.random.default_rng(100 + n)
    discs = []        # foot, up, sideways, size, level, chain
    def chain(p, up, side, size, level, phase):
        up = unit(up + rng.normal(size=3) * 0.16 + UP * 0.10); side = unit(side - up * np.dot(side, up))
        side = unit(side * math.cos(0.35) + np.cross(up, side) * math.sin(0.35) * rng.choice([-1, 1]))
        discs.append((p, up, side, size, level, phase))
        if level >= 7: return
        top = p + up * size * 0.92
        if rng.uniform() < 0.42 and level > 0:
            for sgn in (-1, 1): chain(p + up * size * 0.8 + sgn * side * size * 0.33, unit(up + sgn * side * 0.6), side, size * rng.uniform(0.82, 0.98), level + 1, phase)
        else: chain(top, up, side, size * rng.uniform(0.86, 1.0), level + 1, phase)
    for s in range(11):
        a = s * 2.399963; r = 0.22 * math.sqrt(s / 11); tilt = rng.uniform(0.1, 0.7)
        chain(np.array([r * math.cos(a), 0, r * math.sin(a)]), np.array([math.sin(tilt) * math.cos(a), math.cos(tilt), math.sin(tilt) * math.sin(a)]),
              np.array([-math.sin(a), 0, math.cos(a)]), rng.uniform(0.15, 0.19), 0, s / 11)
    far = max(np.linalg.norm(d[0]) for d in discs) + 0.15; top = 0
    for tag, keep, fat, lod in LODS:
        m = Model(); deepest = [7, 7, 5, 3][lod]; pts = [9, 6, 4, 3][lod]
        for p, up, side, size, level, phase in discs:
            if level > deepest: continue
            # a kidney-shaped disc: narrow at its foot, broad and scalloped across the top
            a = np.linspace(-0.55 * math.pi, 0.55 * math.pi, pts) if pts > 3 else np.array([-1.4, 0, 1.4])
            rim = p + up * size * 0.50 * fat ** 0.5 + size * fat ** 0.5 * (np.outer(np.sin(a) * 0.62, side) + np.outer(np.cos(a) * 0.52 * (1 + 0.07 * np.cos(a * 5)), up))
            c = p + up * size * 0.5
            fn = np.cross(side, up)
            P = np.vstack([c + fn * size * 0.05, p, rim])
            I = [(0, 1, 2)] + [(0, 2 + j, 3 + j) for j in range(pts - 1)] + [(0, 1 + pts, 1)]
            m.add(P, I, 0, np.linalg.norm(c) / far, phase + level * 0.13, np.r_[0.0, 1.0, np.ones(pts)] , np.vstack([fn[None], unit(fn - up * 0.5)[None], unit(fn + 0.5 * unit(rim - c))]))
        h = m.write(f'plant{n}{tag}.mesh')
        if lod == 0: top = h
    return top

def padina(n):
    rng = np.random.default_rng(100 + n)
    fans = []
    for s in range(13):
        a = s * 2.399963; r = 0.50 * math.sqrt((s + 0.3) / 13)
        fans.append((np.array([r * math.cos(a), 0, r * math.sin(a)]), a + rng.uniform(-0.5, 0.5), rng.uniform(0.10, 0.50), rng.uniform(0.36, 0.60),
                     rng.uniform(1.7, 2.7), rng.uniform(0.75, 1.10), s / 13, rng.uniform(0, 6.28)))
    order = rng.permutation(len(fans)); top = 0
    for tag, keep, fat, lod in LODS:
        m = Model(); A = [15, 8, 5, 4][lod]; Rn = [7, 4, 3, 2][lod]
        for i in order[:max(3, int(len(fans) * max(keep, 0.3)))]:
            root, az, tilt, size, sweep, cone, phase, rip = fans[i]
            size = size * min(fat, 1.6) ** 0.4
            axis = np.array([math.sin(tilt) * math.cos(az), math.cos(tilt), math.sin(tilt) * math.sin(az)])
            u = unit(np.cross(axis, [0.2, 0.9, 0.4])); v = np.cross(axis, u)
            th = np.linspace(-sweep / 2, sweep / 2, A); rr = np.linspace(0.04, 1, Rn)
            P = []; tis = []
            for rad in rr:
                for t in th:
                    edge = abs(t) / (sweep / 2)
                    reach = size * rad * (1 - 0.18 * edge ** 3) * (1 + 0.03 * math.sin(t * 7 + rip) * rad)
                    open_ = cone * (1 - 0.35 * rad ** 3)            # the rim rolls inwards
                    P.append(root + axis * reach * math.cos(open_) * (1 + 0.04 * math.sin(t * 5 + rip * 2) * rad) + (math.cos(t) * u + math.sin(t) * v) * reach * math.sin(open_))
                    tis.append(rad)
            I = []
            for k in range(Rn - 1):
                for j in range(A - 1):
                    p = k * A + j; I += [(p, p + 1, p + A + 1), (p, p + A + 1, p + A)]
            P = np.array(P)
            m.add(P, I, root, np.array(tis), phase, np.array(tis))
        h = m.write(f'plant{n}{tag}.mesh')
        if lod == 0: top = h
    return top

def kelp(n):
    """tissue: -1 the stipes and holdfast, 2 a float, else how far along its blade (0 at the float ... 1 at the tip)."""
    rng = np.random.default_rng(100 + n)
    stipes = []         # centre line, its number
    for s in range(5):
        a = s * 2 * math.pi / 5 + rng.uniform(-0.3, 0.3); out_ = np.array([math.cos(a), 0, math.sin(a)])
        length = 3.0 * (1.0 if s == 0 else rng.uniform(0.55, 0.98)); K = 44
        d = unit(UP + out_ * rng.uniform(0.03, 0.10)); C = [out_ * 0.025 + UP * 0.05]
        for k in range(K):
            d = unit(d + rng.normal(size=3) * 0.030 + UP * 0.035 + out_ * 0.002)
            C.append(C[-1] + d * length / K)
        stipes.append((np.array(C), s / 5))
    far = max(np.linalg.norm(C[-1]) for C, _ in stipes) + 0.3
    blades = []         # where it leaves the stipe, the stipe's way there, outwards, its length, width, droop, ripple, stipe's number
    for C, phase in stipes:
        seg = np.linalg.norm(np.diff(C, axis=0), axis=1); run = np.r_[0, np.cumsum(seg)]; total = run[-1]
        at = 0.16 + rng.uniform(0, 0.05); step = 0
        while at < total - 0.01:
            k = min(int(np.searchsorted(run, at)) - 1, len(C) - 2); f = (at - run[k]) / seg[k]
            c = C[k] * (1 - f) + C[k + 1] * f; t = unit(C[k + 1] - C[k])
            a = step * 2.399963 + rng.uniform(-0.3, 0.3); step += 1
            u = unit(np.cross(t, [0.3, 0.1, 0.9])); v = np.cross(t, u); o = math.cos(a) * u + math.sin(a) * v
            young = min(1.0, (total - at) / 0.45)             # the newest blades, at the growing tip, are small and close together
            low = min(1.0, 0.55 + at / 0.5)
            blades.append((c, t, o, rng.uniform(0.52, 0.82) * (0.25 + 0.75 * young) * low, rng.uniform(0.105, 0.145) * (0.4 + 0.6 * young),
                           rng.uniform(0.9, 2.2), rng.uniform(0, 6.28), phase))
            at += rng.uniform(0.075, 0.105) * (0.45 + 0.55 * young)
    # (the stipes' middle lines, for what holds on to one: Sources/SeaHorses.swift moves them as the shader does;
    # and after them every blade's middle line in four points and its width, to tell what the blades hide)
    with open(f'{out}/plant{n}.stipes', 'wb') as f:
        f.write(struct.pack('<IIf', len(stipes), len(stipes[0][0]), far))
        for C, _ in stipes: f.write(np.asarray(C, '<f4').tobytes())
        f.write(struct.pack('<I', len(blades)))
        for c, t, o, length, width, droop, rip, phase in blades:
            d0 = unit(o * 0.85 + t * 0.55); S = np.linspace(0, 1, 4); C = [c + d0 * 0.012]; D = [d0]
            for k in range(1, 4):
                D.append(unit(d0 + (o * 0.15 - UP * droop) * S[k] ** 1.15)); C.append(C[-1] + (S[k] - S[k - 1]) * length * 0.5 * (D[k] + D[k - 1]))
            f.write(np.asarray(C, '<f4').tobytes()); f.write(struct.pack('<f', width))
    order = rng.permutation(len(blades)); top = 0
    for tag, keep, fat, lod in [('', 1.0, 1.0, 0), ('_far', 0.8, 1.15, 1), ('_tiny', 0.7, 1.35, 2), ('_speck', 0.4, 1.9, 3)]:
        m = Model()
        for C, phase in stipes:
            Cs = np.vstack([C[::[1, 2, 4, 8][lod]], C[-1:]])
            r = 0.0085 * (1 - 0.5 * np.linspace(0, 1, len(Cs)) ** 2) * min(fat, 1.5)
            if lod < 2:
                P, I, ring = tube(Cs, r, [5, 3][lod])
                m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, -1.0)
            else:
                T = unit(np.gradient(Cs, axis=0)); W = unit(np.cross(T, [0.3, 0.1, 0.9]))
                P, N, I, _ = strip(Cs, W * r[:, None], unit(np.cross(W, T)))
                m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, -1.0, N)
        if lod < 2:           # the holdfast: a mound of rootlike fingers gripping the ground
            hr = np.random.default_rng(7)
            for h in range([16, 8][lod]):
                a = h * 2.399963; o = np.array([math.cos(a), 0, math.sin(a)]); reach = hr.uniform(0.05, 0.11); high = hr.uniform(0.04, 0.09)
                S = np.linspace(0, 1, 5)
                C = np.outer(S, o) * reach + np.outer(high * (1 - S ** 1.6), UP) + o * 0.01
                P, I, ring = tube(C, 0.011 * (1 - 0.6 * S), 4 if lod == 0 else 3)
                m.add(P, I, 0, 0.0, 0.0, -1.0)
        for i in order[:max(12, int(len(blades) * keep))]:
            c, t, o, length, width, droop, rip, phase = blades[i]
            d0 = unit(o * 0.85 + t * 0.55); side = unit(np.cross(t, o))
            hl = 0.024 * (0.5 + 0.5 * length / 0.65); br = 0.0115 * (0.5 + 0.5 * length / 0.65) * (1 + 0.5 * (fat - 1))
            centre = c + d0 * (0.012 + hl)
            if lod < 2:       # the float: a little pear, narrow end to the stipe
                P, I, N = ball(np.zeros(3), 1.0, lod == 0)
                al = P @ d0; perp = P - np.outer(al, d0)
                P = centre + np.outer(al * hl, d0) + perp * (br * (1 + 0.25 * al))[:, None]
                m.add(P, I, 0, np.linalg.norm(centre) / far, phase, 2.0)
            K = [12, 8, 4, 3][lod]; S = np.linspace(0, 1, K)
            C = np.zeros((K, 3)); C[0] = c + d0 * (0.012 + (2 * hl if lod < 2 else 0)); F = np.zeros((K, 3)); D = np.zeros((K, 3))
            for k in range(K):
                d = unit(d0 + (o * 0.15 - UP * droop) * S[k] ** 1.15)
                D[k] = d; F[k] = unit(np.cross(side, d))
                if k: C[k] = C[k - 1] + (S[k] - S[k - 1]) * length * 0.5 * (D[k] + D[k - 1])
            prof = np.minimum(1, 0.22 + S / 0.14) * np.maximum(1 - S ** 2.4, 0) ** 0.65 + 0.04
            W = np.outer(prof * 0.5 * width * fat, side)
            if lod == 0:      # a puckered blade: a slow wave down its middle, a quicker one along each edge
                Cm = C + F * (0.016 * np.sin(S * 10 + rip) * np.minimum(S / 0.2, 1))[:, None]
                P, N, I, across = strip(Cm, W, F, mid=True)
                edge = 0.022 * np.minimum(S / 0.15, 1) * prof
                P[:K] += F * (edge * np.sin(S * 26 + rip * 2))[:, None]; P[2 * K:] += F * (edge * np.sin(S * 26 + rip * 3 + 2))[:, None]
                m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, np.maximum(np.r_[S, S, S], 0.03))
            else:
                P, N, I, across = strip(C, W, F, tilt=0.3)
                m.add(P, I, 0, np.linalg.norm(P, axis=1) / far, phase, np.maximum(np.r_[S, S], 0.03), N)
        h = m.write(f'plant{n}{tag}.mesh')
        if lod == 0: top = h
    return top

H = [grass(0, 62, 4, 0.92, 0.056, 0.30, 0.60, [6, 4, 2, 1], 0.5),
     grass(1, 30, 6, 2.0, 0.036, 0.16, 1.05, [10, 5, 3, 2], 0.35),
     feather(2), sargassum(3), red(4), halimeda(5), padina(6), kelp(7)]
print('heights', [round(h, 2) for h in H])
