# Makes the Sea Floor's soft animals, which no museum scans (they have no skeleton to scan):
#   coral6  a sea anemone          coral7  a bubble coral
#   coral8  a toadstool leather coral          coral9  a tree soft coral
# each as coralN.mesh, coralN_far.mesh and coralN_tiny.mesh, in the layout of the scanned corals: two uint32
# (vertices, indices), then per vertex 12 float32, then uint32 indices. These need no pictures, so the tangent
# and uv of the scans' layout carry what moves them instead:
#   position, normal, anchor (x, y, z: where this part is rooted), along (0 at the root ... 1 at the tip),
#   phase (the part's own number, 0...1), tissue (which part of the animal: see each one below).
# (A bubble coral's bubbles do not bend: their anchor is the bubble's middle, and along and phase carry its long axis.)
# The shapes follow photographs of the living animals: Heteractis magnifica, Plerogyra sinuosa, Sarcophyton glaucum, Capnella.
# Every animal is centred, stands on y = 0 and reaches 1 from its centre sideways.
# Needs numpy, scipy, scikit-image (the tree's surface) and meshoptimizer (the tree's lighter versions).
import sys, struct, math, numpy as np, meshoptimizer
from scipy.interpolate import PchipInterpolator
from skimage import measure
out = sys.argv[1]

def unit(v): return v / max(np.linalg.norm(v), 1e-12)
def smoothstep(a, b, x): t = np.clip((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t)

class Model:
    def __init__(self): self.parts = []; self.count = 0
    def add(self, P, I, anchor, along, phase, tissue):
        P = np.asarray(P, float); I = np.asarray(I, np.int64); n = len(P)
        c = P.mean(0)
        if np.einsum('ij,ij->i', P[I[:, 0]] - c, np.cross(P[I[:, 1]] - c, P[I[:, 2]] - c)).sum() < 0: I = I[:, ::-1]      # faces look outwards
        col = lambda v: np.broadcast_to(np.asarray(v, float), (n,)).reshape(n, 1)
        self.parts.append((P, I + self.count, np.broadcast_to(np.asarray(anchor, float), (n, 3)), col(along), col(phase), col(tissue)))
        self.count += n
    def arrays(self, warp=None):
        P = np.vstack([p[0] for p in self.parts]); I = np.vstack([p[1] for p in self.parts])
        A = np.vstack([p[2] for p in self.parts]); rest = np.hstack([np.vstack([p[k] for p in self.parts]) for k in (3, 4, 5)])
        if warp: P = warp(P); A = warp(A)
        return P, I, A, rest
    def write(self, path, warp=None, scale=None):
        P, I, A, rest = self.arrays(warp)
        return write(path, P, I, A, rest, scale)

def write(path, P, I, A, rest, scale=None):
    if scale is None: scale = 1 / np.hypot(P[:, 0], P[:, 2]).max()
    P = P * scale; A = A * scale
    N = np.zeros_like(P); fn = np.cross(P[I[:, 1]] - P[I[:, 0]], P[I[:, 2]] - P[I[:, 0]])
    for k in range(3): np.add.at(N, I[:, k], fn)
    N /= np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-12)
    V = np.hstack([P, N, A, rest]).astype('<f4')
    with open(path, 'wb') as f:
        f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
    print(f'  {path.split("/")[-1]}: {len(I)} triangles, height {P[:, 1].max():.2f}')
    return scale

def tube(C, r, sides):
    """A closed-tipped tube along the points C with radius r at each. Returns points, triangles, and each point's ring."""
    K = len(C); T = np.gradient(C, axis=0); T /= np.maximum(np.linalg.norm(T, axis=1, keepdims=True), 1e-12)
    u = np.cross(T[0], [0.31, 0.77, 0.55]); a = 2 * math.pi * np.arange(sides) / sides
    P = []
    for k in range(K):
        u = unit(u - T[k] * np.dot(u, T[k])); v = np.cross(T[k], u)
        P.append(C[k] + r[k] * (np.cos(a)[:, None] * u + np.sin(a)[:, None] * v))
    P.append((C[-1] + T[-1] * r[-1] * 0.7)[None])
    I = []
    for k in range(K - 1):
        for j in range(sides):
            p, q = k * sides + j, k * sides + (j + 1) % sides
            I += [(p, q, q + sides), (p, q + sides, p + sides)]
    for j in range(sides): I.append(((K - 1) * sides + j, (K - 1) * sides + (j + 1) % sides, K * sides))
    return np.vstack(P), np.array(I), np.minimum(np.arange(K * sides + 1) // sides, K - 1)

def revolve(profile, around, points):
    """A (radius, height) outline, smoothed and turned about the y axis. Returns points, triangles, each point's place 0...1 along the outline."""
    prof = np.array(profile, float); d = np.r_[0, np.cumsum(np.linalg.norm(np.diff(prof, axis=0), axis=1))]; d /= d[-1]
    u = np.linspace(0, 1, points); rr = np.maximum(PchipInterpolator(d, prof[:, 0])(u), 0); yy = PchipInterpolator(d, prof[:, 1])(u)
    a = 2 * math.pi * np.arange(around) / around
    P = np.stack([np.outer(rr, np.cos(a)), np.repeat(yy[:, None], around, 1), np.outer(rr, np.sin(a))], -1).reshape(-1, 3)
    I = []
    for k in range(points - 1):
        for j in range(around):
            p, q = k * around + j, k * around + (j + 1) % around
            I += [(p, q, q + around), (p, q + around, p + around)]
    I = np.array(I); P3 = P[I]
    I = I[np.linalg.norm(np.cross(P3[:, 1] - P3[:, 0], P3[:, 2] - P3[:, 0]), axis=1) > 1e-10]      # none at the poles
    return P, I, np.repeat(u, around)

def icosphere(n):
    t = (1 + 5 ** 0.5) / 2
    P = [unit(np.array(p, float)) for p in [(-1, t, 0), (1, t, 0), (-1, -t, 0), (1, -t, 0), (0, -1, t), (0, 1, t), (0, -1, -t), (0, 1, -t), (t, 0, -1), (t, 0, 1), (-t, 0, -1), (-t, 0, 1)]]
    I = [(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
         (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)]
    for _ in range(n):
        mid = {}; J = []
        def m(a, b):
            key = (min(a, b), max(a, b))
            if key not in mid: mid[key] = len(P); P.append(unit(P[a] + P[b]))
            return mid[key]
        for a, b, c in I:
            ab, bc, ca = m(a, b), m(b, c), m(c, a); J += [(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)]
        I = J
    return np.array(P), np.array(I)

# ---- sea anemone (Heteractis magnifica): a smooth column, a folded disc, and hundreds of long thin blunt tentacles
# that hang over its edge in bunches ----
# tissue: -1 the column, -0.5 the disc, 0...1 along a tentacle
def anemone(path, tentacles, sides, rings, fat, around):
    rng = np.random.default_rng(11); disc = 0.60; total = 520
    m = Model()
    P, I, u = revolve([(0, 0), (0.34, 0), (0.42, 0.06), (0.46, 0.2), (0.44, 0.34), (0.5, 0.42), (0.62, 0.46), (0.66, 0.49),
                       (0.62, 0.515), (0.45, 0.5), (0.25, 0.485), (0.08, 0.478), (0.04, 0.49), (0, 0.47)], around, around)
    m.add(P, I, (0, 0, 0), 0, 0, np.where(u > 0.62, -0.5, -1.0))
    spec = []
    for i in range(total):
        rd = disc * 0.96 * math.sqrt((i + 0.5) / total) + 0.03; th = i * 2.39996 + rng.uniform(-0.2, 0.2)
        spec.append((rd, th, rng.uniform(-0.15, 0.15), rng.uniform(-0.3, 0.3), rng.uniform(0, 0.2), rng.normal(size=3), rng.uniform(0.85, 1.15), rng.uniform()))
    order = np.random.default_rng(3).permutation(total)[:tentacles]
    s = 1 - (1 - np.linspace(0, 1, rings)) ** 1.35           # more rings near the tip, where it swells and closes
    for i in order:
        rd, th, dtilt, dth, dl, curl, thick, phase = spec[i]
        q = rd / disc
        tilt = 0.10 + 1.15 * q ** 1.3 + dtilt
        outward = np.array([math.cos(th + dth), 0, math.sin(th + dth)])
        d0 = math.cos(tilt) * np.array([0, 1.0, 0]) + math.sin(tilt) * outward
        L = 0.40 + dl + 0.08 * q
        x, z = rd * math.cos(th), rd * math.sin(th)
        lean = np.array([math.sin(3.1 * x + 1.7 * z + 0.5), 0, math.sin(2.3 * z - 2.9 * x + 1.1)])       # neighbours lean the same way: bunches
        bend = 0.55 * lean + 0.35 * curl + 0.25 * outward
        droop = 0.5 + 0.9 * q
        root = np.array([x, 0.485 + 0.03 * q * q - 0.03, z])
        C = [root]
        for k in range(1, rings):
            sm = 0.5 * (s[k] + s[k - 1])
            C.append(C[-1] + unit(d0 + sm * bend - np.array([0, droop * sm * sm, 0])) * L * (s[k] - s[k - 1]))
        r0 = 0.019 * thick * fat
        r = (r0 * (1 - 0.15 * s) + 0.006 * fat * np.exp(-((s - 0.90) / 0.07) ** 2)) * np.sqrt(np.maximum(1 - np.maximum((s - 0.94) / 0.06, 0) ** 2, 0.04))
        P, I, ring = tube(np.array(C), r, sides)
        m.add(P, I, root, s[ring] * (L / 0.5), phase, s[ring])
    def warp(P):
        th = np.arctan2(P[:, 2], P[:, 0]); r = np.hypot(P[:, 0], P[:, 2])
        f = smoothstep(0.3, disc, r) * smoothstep(0.2, 0.45, P[:, 1])
        k = 1 + 0.07 * np.sin(5 * th + 2.3) * f
        return np.stack([P[:, 0] * k, P[:, 1] + 0.11 * np.sin(5 * th + 1.0) * f * np.minimum(r / disc, 1.4), P[:, 2] * k], 1)
    return m.write(path, warp, 1 / 1.22)

# ---- bubble coral (Plerogyra sinuosa): grape-sized bladders of water, long ones, lying over one another like
# grapes in a bunch, over a low skeleton ----
# tissue: -1 the skeleton between them, 0...1 from a bubble's foot to its crown
def octa(v):
    v = v / np.abs(v).sum()
    if v[2] < 0: v[:2] = (1 - np.abs(v[1::-1])) * np.where(v[:2] >= 0, 1.0, -1.0)
    return v[0], v[1]
def bubble(path, level, share=1.0):
    rng = np.random.default_rng(23)
    m = Model()
    P, I, u = revolve([(0, 0), (0.70, 0), (0.74, 0.08), (0.6, 0.24), (0.3, 0.33), (0, 0.36)], 20, 12)
    m.add(P, I, (0, 0, 0), 0, 0, -1)
    S, F = icosphere(level)
    placed = []
    for _ in range(12000):
        d = unit(rng.normal(size=3))
        if d[1] < -0.12: continue
        b = rng.uniform(0.085, 0.150)
        az = math.atan2(d[2], d[0])
        lump = 1 + 0.16 * math.sin(2 * az + 0.8) + 0.09 * math.sin(5 * az)       # the colony is no neat dome
        n = unit(np.array([d[0] / 0.78, d[1] / 0.42, d[2] / 0.78]))
        c = np.array([0.78 * lump * d[0], 0.06 + 0.42 * lump * d[1], 0.78 * lump * d[2]]) + n * b * 0.45
        if any(np.linalg.norm(c - c2) < 0.62 * (b + b2) for c2, b2, _ in placed): continue
        placed.append((c, b, n))
    for c, b, n in placed[:int(len(placed) * share)]:
        down = np.array([c[0], -0.6, c[2]]); down = unit(down - n * np.dot(down, n))       # they hang outwards and down the colony's sides
        swirl = np.array([math.sin(4.0 * c[2] + 1.0), 0, math.sin(4.0 * c[0] + 2.0)]); swirl = swirl - n * np.dot(swirl, n)
        axis = unit(n * rng.uniform(0.5, 0.9) + 0.6 * down + 0.4 * swirl + 0.2 * rng.normal(size=3))
        e1 = unit(np.cross(axis, [0.3, 0.9, 0.2])); e2 = np.cross(axis, e1)
        t = S[:, 1]                                            # -1 at the foot ... 1 at the crown
        long = b * rng.uniform(1.4, 1.9) * (1 if share == 1.0 else 1.25)
        wide = b * (1 if share == 1.0 else 1.25) * (1.0 + 0.12 * t) * (1 + 0.05 * np.sin(3.1 * S[:, 0] + rng.uniform(0, 6)) * np.sin(2.7 * S[:, 2] + rng.uniform(0, 6)))
        mid = c + axis * long * 0.2
        P = mid + (S[:, 0] * wide)[:, None] * e1 + (S[:, 2] * wide)[:, None] * e2 + (t * long)[:, None] * axis
        ex, ey = octa(axis.copy())
        m.add(P, F, mid, ex, ey, (t + 1) / 2)
    return m.write(path, None, 1 / 1.12), len(placed)

# ---- toadstool leather coral (Sarcophyton): a short thick stalk under a cap thrown into deep folds like a ruff,
# the cap covered evenly with small polyps, each a short stem with a little star at its end ----
# tissue: -1 the stalk and the cap's underside, -0.5 the cap's top, 0...1 along a polyp
def toadstool(path, polyps, sides, cuts, fat, around):
    rng = np.random.default_rng(31); total = 1300
    top = [(1.0, 0.565), (0.955, 0.625), (0.8, 0.62), (0.5, 0.60), (0.2, 0.57), (0, 0.56)]
    m = Model()
    P, I, u = revolve([(0, 0), (0.30, 0), (0.33, 0.04), (0.28, 0.2), (0.30, 0.36), (0.5, 0.46), (0.85, 0.50), (0.97, 0.52)] + top, around, around // 2 + 12)
    m.add(P, I, (0, 0, 0), 0, 0, np.where(u > 0.66, -0.5, -1.0))
    tr = np.array(top)[::-1]
    s = np.array(cuts)
    for i in range(0, total, max(1, total // max(polyps, 1))) if polyps else []:
        rd = 0.97 * math.sqrt((i + 0.5) / total) + 0.02; th = i * 2.39996 + rng.uniform(-0.15, 0.15)
        tilt = 0.5 * rd + rng.uniform(-0.2, 0.2); dth = rng.uniform(-0.6, 0.6); L = rng.uniform(0.05, 0.07); phase = rng.uniform()
        d0 = math.cos(tilt) * np.array([0, 1.0, 0]) + math.sin(tilt) * np.array([math.cos(th + dth), 0, math.sin(th + dth)])
        root = np.array([rd * math.cos(th), np.interp(rd, tr[:, 0], tr[:, 1]) - 0.008, rd * math.sin(th)])
        C = np.array([root + d0 * L * v for v in s])
        r = fat * (0.006 + 0.011 * smoothstep(0.55, 0.85, s)) * np.sqrt(np.maximum(1 - np.maximum((s - 0.9) / 0.1, 0) ** 2, 0.06))
        P, I, ring = tube(C, r, sides)
        m.add(P, I, root, s[ring], phase, s[ring])
    def warp(P):
        th = np.arctan2(P[:, 2], P[:, 0]); r = np.hypot(P[:, 0], P[:, 2])
        f = smoothstep(0.22, 1.0, r) * smoothstep(0.30, 0.45, P[:, 1])
        fold = 0.6 * np.sin(4 * th + 0.7 + 0.9 * np.sin(th + 1.0)) + 0.4 * np.sin(7 * th + 2.1 + 0.7 * np.sin(2 * th))      # no two folds alike
        edge = smoothstep(0.6, 1.0, r) * f; turn = 13 * th + 1.3 + 1.5 * np.sin(3 * th)            # and the edge itself is frilled
        k = 1 - 0.15 * fold * f - 0.04 * np.cos(turn) * edge
        y = P[:, 1] + f * r * r * 0.24 * fold + 0.10 * f * r * r + 0.07 * np.sin(turn) * edge
        return np.stack([P[:, 0] * k, y, P[:, 2] * k], 1)
    return m.write(path, warp, 1 / 1.14)

# ---- tree soft coral (Capnella): a pale fleshy trunk dividing into arms, the arms into branches, one unbroken skin;
# the branches bristle with short twigs of polyps ----
# tissue: 0 the trunk ... 0.6 the branches (the skin), 1 the twigs
def tree(path):
    rng = np.random.default_rng(47)
    caps = []      # (a, b, ra, rb, family, tissue)   family 0 is the trunk
    twigs = []     # (root, direction, length, family)
    roots = {0: np.zeros(3)}
    t1, t2 = np.array([0.03, 0.25, 0.02]), np.array([0.0, 0.50, -0.02])
    caps += [(np.array([0, -0.05, 0.0]), t1, 0.17, 0.15, 0, 0.0), (t1, t2, 0.15, 0.12, 0, 0.0)]
    def bristle(a, b, fam, n):
        for k in range(n):
            t = 0.2 + 0.8 * (k + rng.uniform(0, 1)) / n
            along = unit(b - a)
            twigs.append((a + (b - a) * t, unit(0.45 * along + unit(rng.normal(size=3)) + np.array([0, 0.25, 0])), rng.uniform(0.07, 0.12), fam))
    arms = 6
    for bnum in range(arms):
        fam = bnum + 1
        az = bnum * 2 * math.pi / arms + rng.uniform(-0.3, 0.3); el = rng.uniform(0.55, 1.05) if bnum else 1.35
        d = np.array([math.cos(el) * math.cos(az), math.sin(el), math.cos(el) * math.sin(az)])
        a = np.array([0.03 * math.cos(az), rng.uniform(0.34, 0.50), 0.03 * math.sin(az)])
        L = rng.uniform(0.6, 0.85)
        mid = a + d * L * 0.5; d2 = unit(d + np.array([0, -0.25, 0]) + 0.25 * rng.normal(size=3)); b = mid + d2 * L * 0.5
        caps += [(a, mid, 0.085, 0.062, fam, 0.25), (mid, b, 0.062, 0.040, fam, 0.45)]
        roots[fam] = a
        bristle(mid + (b - mid) * 0.5, b + d2 * 0.03, fam, 16)
        for snum in range(9):
            t = 0.28 + 0.72 * (snum + rng.uniform(0.1, 0.9)) / 9
            p = a + (mid - a) * (t * 2) if t < 0.5 else mid + (b - mid) * (t * 2 - 1)
            along = d if t < 0.5 else d2
            side = unit(np.cross(along, rng.normal(size=3)))
            sd = unit(0.5 * along + 0.85 * side + np.array([0, 0.25, 0]))
            e = p + sd * rng.uniform(0.14, 0.25)
            caps.append((p, e, 0.032, 0.022, fam, 0.7))
            bristle(p, e + sd * 0.02, fam, 22)
    lo = np.min([np.minimum(a, b) - 0.2 for a, b, *_ in caps], 0); hi = np.max([np.maximum(a, b) + 0.2 for a, b, *_ in caps], 0); lo[1] = 0
    h = 0.008
    ax = [np.arange(lo[k], hi[k], h) for k in range(3)]
    D = np.full([len(a) for a in ax], 1.0)
    def box(c0, c1, pad):
        return tuple(slice(max(int((min(c0[k], c1[k]) - pad - lo[k]) / h), 0), min(int((max(c0[k], c1[k]) + pad - lo[k]) / h) + 2, len(ax[k]))) for k in range(3))
    def smin(a, b, k): t = np.clip(0.5 + 0.5 * (b - a) / k, 0, 1); return b + (a - b) * t - k * t * (1 - t)
    def capsule(Q, a, b, ra, rb):
        ab = b - a; t = np.clip(((Q - a) @ ab) / (ab @ ab), 0, 1)
        return np.linalg.norm(Q - a - t[..., None] * ab, axis=-1) - (ra + (rb - ra) * t)
    for a, b, ra, rb, _, _ in caps:
        sl = box(a, b, 0.25); Q = np.stack(np.meshgrid(ax[0][sl[0]], ax[1][sl[1]], ax[2][sl[2]], indexing='ij'), -1)
        D[sl] = smin(D[sl], capsule(Q, a, b, ra, rb), 0.045)
    P, I, _, _ = measure.marching_cubes(D, 0.0, spacing=(h, h, h)); P = P + lo; I = I.astype(np.int64)
    # which limb each point of the skin belongs to: it bends about that limb's root
    best = np.full(len(P), 9.0); fam = np.zeros(len(P), int); wsum = np.zeros(len(P)); tsum = np.zeros(len(P))
    for a, b, ra, rb, f, tis in caps:
        d = capsule(P, a, b, ra, rb); near = d < best; best[near] = d[near]; fam[near] = f
        w = np.exp(-np.maximum(d, 0) / 0.03); wsum += w; tsum += w * tis
    A = np.array([roots[f] for f in fam]); phase = (fam * 0.61803) % 1.0
    along = np.where(fam > 0, np.clip(np.linalg.norm(P - A, axis=1) / 0.8, 0, 1.3), 0.0)
    scale = None
    for name, triangles, every, sides, cuts, fat in (('', 30000, 1, 4, [0, 0.35, 0.65, 0.85, 1.0], 1.0), ('_far', 6000, 2, 3, [0, 0.6, 1.0], 1.7), ('_tiny', 900, 7, 3, [0, 1.0], 3.2)):
        dest = np.zeros(I.size, dtype=np.uint32); J = np.ascontiguousarray(I.astype(np.uint32).ravel()); Pf = np.ascontiguousarray(P.astype(np.float32))
        n = meshoptimizer.simplify(dest, J, Pf, target_index_count=triangles * 3, target_error=0.5)
        K = dest[:n].astype(np.int64); used = np.unique(K); remap = np.zeros(len(P), np.int64); remap[used] = np.arange(len(used))
        m = Model(); trng = np.random.default_rng(5)
        m.add(P[used], remap[K].reshape(-1, 3), A[used], along[used], phase[used], (tsum / wsum)[used])
        s = np.array(cuts)
        for root, d, L, f in twigs[::every]:
            C = np.array([root + d * L * v for v in s])
            r = fat * (0.0095 * (1 - 0.3 * s) + 0.005 * np.exp(-((s - 0.85) / 0.12) ** 2)) * np.sqrt(np.maximum(1 - np.maximum((s - 0.9) / 0.1, 0) ** 2, 0.08))
            Pt, It, ring = tube(C, r, sides)
            m.add(Pt, It, roots[f], np.clip(np.linalg.norm(Pt - roots[f], axis=1) / 0.8, 0, 1.3), (f * 0.61803) % 1.0, 1.0)
            if every == 1 and len(cuts) > 3:           # near: each twig carries two short side twigs, the polyps' own stalks
                for at in (0.4, 0.7):
                    sd = unit(np.cross(d, trng.normal(size=3)) + 0.5 * d); base = root + d * L * at
                    C2 = np.array([base + sd * L * 0.42 * v for v in (0, 0.6, 1.0)])
                    Pt, It, ring = tube(C2, np.array([0.0075, 0.009, 0.004]), 3)
                    m.add(Pt, It, roots[f], np.clip(np.linalg.norm(Pt - roots[f], axis=1) / 0.8, 0, 1.3), (f * 0.61803) % 1.0, 1.0)
        scale = m.write(path + name + '.mesh', None, scale)

print('anemone')
anemone(f'{out}/coral6.mesh', 520, 6, 11, 1.0, 48); anemone(f'{out}/coral6_far.mesh', 520, 4, 6, 1.1, 24); anemone(f'{out}/coral6_tiny.mesh', 170, 3, 3, 1.9, 12)
print('bubble coral')
print('  bubbles', bubble(f'{out}/coral7.mesh', 2)[1]); bubble(f'{out}/coral7_far.mesh', 1); bubble(f'{out}/coral7_tiny.mesh', 1, 0.5)
print('toadstool')
toadstool(f'{out}/coral8.mesh', 1300, 5, [0, 0.5, 0.7, 0.85, 0.93, 1.0], 1.0, 96); toadstool(f'{out}/coral8_far.mesh', 1300, 3, [0, 0.8, 1.0], 1.4, 48); toadstool(f'{out}/coral8_tiny.mesh', 0, 3, [0, 1], 1, 24)
print('tree')
tree(f'{out}/coral9')
