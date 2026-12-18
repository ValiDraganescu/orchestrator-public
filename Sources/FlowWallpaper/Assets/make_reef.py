# Makes the Sea Floor's reef fish, each as reefN.mesh:
#   1 blue tang (Paracanthurus hepatus)        2 clownfish (Amphiprion ocellaris)     3 yellow tang (Zebrasoma flavescens)
#   4 powder blue tang (Acanthurus leucosternon)   5 regal angelfish (Pygoplites diacanthus)
#   6 bicolor angelfish (Centropyge bicolor)   7 raccoon butterflyfish (Chaetodon lunula)
# and the hunter among them, as reef8.mesh: a great barracuda (Sphyraena barracuda). Its kind in the mesh is 9: 8 is
# the fishing tackle's (make_tackle.py).
# In the layout of the neon tetra (make_fish.py): one unit long, nose at x = +0.5, the tail's end at x = -0.5, y up,
# z to its left side; and the same fields, but `part` is 8 x the kind of fish + the part:
#   0 body, 1 tail fin, 2 back fin, 3 anal fin, 4 belly fins, 5 breast fins, 7 an eye
# The shapes follow photographs of the living fish, side on. The colours are painted by the shader (sbReefPaint).
# Run it as: python make_reef.py <this folder>
import sys, struct, math, numpy as np
out = sys.argv[1]

def unit(v): return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-12)
def sstep(a, b, x): t = min(max((x - a) / (b - a), 0.0), 1.0); return t * t * (3 - 2 * t)

def curve(points, s):
    """A smooth line through the points (Catmull-Rom), read at s."""
    P = np.array(points, float); x, y = P[:, 0], P[:, 1]
    k = int(np.clip(np.searchsorted(x, s) - 1, 0, len(x) - 2))
    t = (s - x[k]) / (x[k + 1] - x[k])
    m0 = (y[k + 1] - y[max(k - 1, 0)]) / (x[k + 1] - x[max(k - 1, 0)]) * (x[k + 1] - x[k])
    m1 = (y[min(k + 2, len(x) - 1)] - y[k]) / (x[min(k + 2, len(x) - 1)] - x[k]) * (x[k + 1] - x[k])
    return float((2 * t ** 3 - 3 * t ** 2 + 1) * y[k] + (t ** 3 - 2 * t ** 2 + t) * m0 + (-2 * t ** 3 + 3 * t ** 2) * y[k + 1] + (t ** 3 - t ** 2) * m1)

class Fish:
    """A fish's outline from the side: its back and its belly from the nose (s = 0) to the root of the tail, how
    wide it is, and its fins."""
    def __init__(self, kind, top, bot, wide, end, sharp, tail, back, anal, breast, belly, eye, name=None):
        self.kind, self.topP, self.botP, self.wideP, self.end, self.sharp = kind, top, bot, wide, end, sharp
        self.name = name or f'reef{kind}.mesh'
        self.tail, self.back, self.anal, self.breast, self.belly, self.eye = tail, back, anal, breast, belly, eye
    def top(self, s): return curve(self.topP, s)
    def bottom(self, s): return curve(self.botP, s)
    def wide(self, s): return curve(self.wideP, s)
    def flank(self, s, y):
        """How far out the body's side is at height y, a distance s back from the nose."""
        t, b = self.top(s), self.bottom(s)
        cy = min(max((y - 0.5 * (t + b)) / max(0.5 * (t - b), 1e-6), -1), 1)
        return 0.5 * self.wide(s) * max(1 - cy * cy, 0) ** (0.5 * self.sharp)

def make(F, rings=56, A=36):
    V = []; I = []
    def add(P, T, part, s, h, flex, u, v):
        P = np.asarray(P, float); T = np.asarray(T, np.int64).reshape(-1, 3)
        N = np.zeros_like(P); f = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
        for k in range(3): np.add.at(N, T[:, k], f)
        N = unit(N)
        n = len(P); base = sum(len(x) for x in V)
        col = lambda a: np.broadcast_to(np.asarray(a, float), (n,)).reshape(n, 1)
        V.append(np.hstack([P, N, col(s), col(h), col(F.kind * 8 + part), col(flex), col(u), col(v)]))
        I.append(T + base)

    # the body: rings from the nose to the root of the tail, closer together at the nose
    S = np.r_[0.0, 0.004, F.end * np.linspace(0.012 / F.end, 1, rings) ** 1.0]
    S = np.unique(np.r_[S, np.linspace(0, 0.06, 9)])
    P = []; ss = []; hh = []
    for s in S:
        t, b, w = F.top(s), F.bottom(s), F.wide(s)
        c, d = 0.5 * (t + b), max(t - b, 1e-4)
        for j in range(A):
            a = 2 * math.pi * (j + 0.5) / A; cy, cz = math.sin(a), math.cos(a)
            P.append((0.5 - s, c + 0.5 * d * cy, 0.5 * w * math.copysign(abs(cz) ** F.sharp, cz))); ss.append(s); hh.append(cy)
    T = []
    for k in range(len(S) - 1):
        for j in range(A):
            p, q = k * A + j, k * A + (j + 1) % A
            T += [(p, q + A, q), (p, p + A, q + A)]
    nose = len(P); P.append((0.5 + 0.002, 0.5 * (F.top(0) + F.bottom(0)), 0)); ss.append(0); hh.append(0)
    T += [(nose, j, (j + 1) % A) for j in range(A)]
    last = len(P); P.append((0.5 - F.end - 0.004, 0.5 * (F.top(F.end) + F.bottom(F.end)), 0)); ss.append(F.end); hh.append(0)
    T += [(last, (len(S) - 1) * A + (j + 1) % A, (len(S) - 1) * A + j) for j in range(A)]
    add(P, T, 0, ss, hh, 0, 0, 0)

    def fin(part, feet, tips, rows=5):
        """A fin as a sheet: from its feet (points on the body) out to its tips, ray by ray."""
        feet = np.array(feet, float); tips = np.array(tips, float); R = len(feet)
        P = []; ss = []; uu = []; vv = []
        for r in range(R):
            for k in range(rows):
                u = k / (rows - 1); p = feet[r] * (1 - u) + tips[r] * u
                P.append(p); ss.append(0.5 - p[0]); uu.append(u); vv.append(r / (R - 1))
        T = []
        for r in range(R - 1):
            for k in range(rows - 1):
                p = r * rows + k; T += [(p, p + rows, p + rows + 1), (p, p + rows + 1, p + 1)]
        add(P, T, part, ss, 0, uu, uu, vv)

    # the tail fin: a fan of rays from the root; `reach` says how far back each ray's tip is (1: the fish's end)
    root, half, spread, reach = F.tail
    mid = 0.5 * (F.top(F.end) + F.bottom(F.end))
    feet = []; tips = []
    for v in np.linspace(-1, 1, 25):
        foot = np.array([0.5 - root, mid + half * v, 0.0]); ang = math.radians(spread) * v
        far = (1 - root) * reach(abs(v)) / math.cos(ang)
        feet.append(foot); tips.append(foot + far * np.array([-math.cos(ang), math.sin(ang), 0.0]))
    fin(1, feet, tips, rows=6)
    # the back fin and the anal fin: along the back and the belly, each ray so long and raked so far back
    for part, (s0, s1, n, tall, rake), edge, up in ((2, F.back, F.top, 1), (3, F.anal, F.bottom, -1)):
        feet = []; tips = []
        for t in np.linspace(0, 1, n):
            s = s0 + (s1 - s0) * t; foot = np.array([0.5 - s, edge(s) - up * 0.008, 0.0]); ang = math.radians(rake(t))
            feet.append(foot); tips.append(foot + (tall(t) + 0.008) * np.array([-math.cos(ang), up * math.sin(ang), 0.0]))
        fin(part, feet, tips)
    for sgn in (-1, 1):
        # a belly fin
        s, long = F.belly; feet = []; tips = []
        for t in np.linspace(0, 1, 5):
            foot = np.array([0.5 - s - 0.03 * t, F.bottom(s + 0.03 * t) + 0.008, sgn * 0.012])
            ang = math.radians(60 - 28 * t); far = long * (1 - 0.45 * t)
            feet.append(foot); tips.append(foot + far * np.array([-math.cos(ang), -math.sin(ang), sgn * 0.22 * math.sin(ang)]))
        fin(4, feet, tips, rows=4)
        # a breast fin: a fan from its root on the flank, lying back along the side and standing a little off it
        s, y, long, a0, a1, shape = F.breast; feet = []; tips = []
        for t in np.linspace(0, 1, 9):
            fy = y + 0.022 * (0.5 - t) * 2 * (long / 0.13)
            foot = np.array([0.5 - s - 0.006 * t, fy, sgn * F.flank(s + 0.006 * t, fy) * 0.94])
            ang = math.radians(a0 + (a1 - a0) * t); far = long * shape(t)
            feet.append(foot); tips.append(foot + far * np.array([-math.cos(ang) * 0.93, math.sin(ang) * 0.93, sgn * 0.36]))
        fin(5, feet, tips, rows=5)
        # an eye: a low dome standing out of the side of the head
        ex, ey, er = F.eye; R, segs = 8, 28; bulge = 0.30 * er
        P = [(ex, ey, sgn * (F.flank(0.5 - ex, ey) + bulge))]; uu = [0.0]
        for k in range(1, R + 1):
            r = k / R
            for j in range(segs):
                a = 2 * math.pi * j / segs; x = ex + er * r * math.cos(a); y = ey + er * r * math.sin(a)
                P.append((x, y, sgn * (F.flank(0.5 - x, y) + bulge * (1 - r * r) ** 0.8 - 0.0015 * r ** 8))); uu.append(r)
        T = [(0, 1 + j, 1 + (j + 1) % segs) for j in range(segs)]
        for k in range(R - 1):
            for j in range(segs):
                p = 1 + k * segs + j; q = 1 + k * segs + (j + 1) % segs
                T += [(p, p + segs, q + segs), (p, q + segs, q)]
        T = np.array(T)
        if sgn < 0: T = T[:, ::-1]
        P = np.array(P)
        add(P, T, 7, 0.5 - P[:, 0], 0, 0, uu, 0)

    V = np.vstack(V).astype('<f4'); I = np.vstack(I)
    # the body's and the eyes' normals away from the fish's middle (the fins' either way: they are seen from both sides)
    part = np.round(V[:, 8]) % 8
    mid = np.array([0.5 * (F.top(min(max(0.5 - x, 0), F.end)) + F.bottom(min(max(0.5 - x, 0), F.end))) for x in V[:, 0]])
    away = V[:, 0:3] - np.c_[V[:, 0], mid, np.zeros(len(V))]
    flip = ((part == 0) | (part == 7)) & (np.einsum('ij,ij->i', V[:, 3:6], away) < 0)
    V[flip, 3:6] *= -1
    name = F.name
    with open(f'{out}/{name}', 'wb') as f:
        f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
    print(f'{name}: {len(I)} triangles, {len(V)} points, x {V[:, 0].min():.3f} to {V[:, 0].max():.3f}, y {V[:, 1].min():.3f} to {V[:, 1].max():.3f}, z to {V[:, 2].max():.3f}, eye {F.eye}')

def scaled(points, k, lift=0.0): return [(s, y * k + lift) for s, y in points]
# the tails: cut straight with the corners a little longer; rounded; a shallow crescent
straight = lambda v: 0.90 + 0.10 * v ** 2.5
rounded = lambda v: (1 - 0.30 * v ** 2.2) * math.cos(math.radians(46) * v)
crescent = lambda v: 0.72 + 0.28 * v ** 1.6
pointed = lambda t: 1 - 0.55 * t ** 1.3                         # a breast fin's upper rays the longest
paddle = lambda t: 0.72 + 0.28 * math.sin(math.pi * (0.12 + 0.80 * t)) ** 0.7       # round

# The surgeonfish: a deep oval, flat-sided, a small mouth low on a steep head, a narrow root to the tail.
TANG_TOP = [(0, -0.020), (0.012, 0.004), (0.04, 0.045), (0.09, 0.095), (0.16, 0.145), (0.26, 0.185), (0.38, 0.198), (0.50, 0.185),
            (0.61, 0.148), (0.70, 0.095), (0.765, 0.050), (0.80, 0.036), (0.83, 0.036)]
TANG_BOT = [(0, -0.032), (0.012, -0.050), (0.04, -0.077), (0.09, -0.112), (0.16, -0.152), (0.26, -0.188), (0.38, -0.202), (0.50, -0.190),
            (0.61, -0.152), (0.70, -0.098), (0.765, -0.052), (0.80, -0.036), (0.83, -0.036)]
TANG_WIDE = [(0, 0.012), (0.02, 0.040), (0.06, 0.072), (0.12, 0.100), (0.22, 0.124), (0.34, 0.130), (0.50, 0.112), (0.65, 0.074), (0.76, 0.036), (0.83, 0.022)]
blue_tang = Fish(1, TANG_TOP, TANG_BOT, TANG_WIDE, 0.82, 1.0,
    tail=(0.812, 0.034, 36, straight),
    back=(0.165, 0.782, 30, lambda t: 0.060 * sstep(-0.05, 0.16, t) * (1 - 0.20 * t) * (0.45 + 0.55 * sstep(1.0, 0.90, t)), lambda t: 68 - 34 * t),
    anal=(0.455, 0.782, 18, lambda t: 0.056 * sstep(-0.08, 0.20, t) * (1 - 0.15 * t) * (0.45 + 0.55 * sstep(1.0, 0.86, t)), lambda t: 64 - 30 * t),
    breast=(0.262, -0.030, 0.135, 8, -52, pointed), belly=(0.30, 0.075), eye=(0.5 - 0.118, 0.066, 0.022))

# The clownfish: a plump oval with a blunt head; every fin round; the back fin in two lobes.
CLOWN_TOP = [(0, 0.004), (0.012, 0.034), (0.04, 0.072), (0.09, 0.116), (0.17, 0.154), (0.27, 0.176), (0.37, 0.178), (0.48, 0.163),
             (0.58, 0.134), (0.67, 0.098), (0.73, 0.070), (0.77, 0.058), (0.80, 0.058)]
CLOWN_BOT = [(0, -0.010), (0.012, -0.040), (0.04, -0.072), (0.09, -0.110), (0.17, -0.148), (0.27, -0.172), (0.37, -0.178), (0.48, -0.165),
             (0.58, -0.135), (0.67, -0.098), (0.73, -0.070), (0.77, -0.058), (0.80, -0.058)]
CLOWN_WIDE = [(0, 0.020), (0.02, 0.060), (0.06, 0.104), (0.12, 0.140), (0.22, 0.164), (0.34, 0.164), (0.48, 0.136), (0.62, 0.092), (0.72, 0.056), (0.80, 0.034)]
def clown_back(t):
    lobe = 0.040 * math.sin(math.pi * min(t / 0.56, 1)) ** 0.7 if t < 0.56 else 0.072 * math.sin(math.pi * (t - 0.56) / 0.44) ** 0.55
    return (0.040 + lobe) * (0.35 + 0.65 * sstep(0, 0.10, t)) * (0.40 + 0.60 * sstep(1.0, 0.90, t))
clownfish = Fish(2, CLOWN_TOP, CLOWN_BOT, CLOWN_WIDE, 0.79, 0.90,
    tail=(0.775, 0.054, 46, rounded),
    back=(0.215, 0.745, 30, clown_back, lambda t: 78 - 36 * t),
    anal=(0.535, 0.745, 16, lambda t: 0.024 + 0.092 * math.sin(math.pi * (0.06 + 0.88 * t)) ** 0.6, lambda t: 74 - 34 * t),
    breast=(0.255, -0.040, 0.150, 14, -64, paddle), belly=(0.33, 0.115), eye=(0.5 - 0.098, 0.046, 0.027))

# The yellow tang: a disc with a snout drawn out before it, and back and anal fins it raises like sails.
YTANG_TOP = [(0, -0.040), (0.012, -0.026), (0.05, -0.008), (0.09, 0.028), (0.13, 0.086), (0.19, 0.154), (0.28, 0.208), (0.40, 0.228),
             (0.52, 0.208), (0.63, 0.155), (0.71, 0.094), (0.765, 0.048), (0.80, 0.033), (0.83, 0.033)]
YTANG_BOT = [(0, -0.052), (0.012, -0.066), (0.05, -0.086), (0.09, -0.114), (0.13, -0.148), (0.19, -0.190), (0.28, -0.230), (0.40, -0.245),
             (0.52, -0.220), (0.63, -0.162), (0.71, -0.097), (0.765, -0.050), (0.80, -0.033), (0.83, -0.033)]
YTANG_WIDE = [(0, 0.010), (0.02, 0.030), (0.06, 0.048), (0.12, 0.078), (0.22, 0.112), (0.34, 0.122), (0.50, 0.106), (0.65, 0.070), (0.76, 0.034), (0.83, 0.020)]
yellow_tang = Fish(3, YTANG_TOP, YTANG_BOT, YTANG_WIDE, 0.82, 1.05,
    tail=(0.812, 0.032, 36, straight),
    back=(0.205, 0.785, 34, lambda t: 0.175 * sstep(-0.10, 0.30, t) ** 0.8 * (1 - 0.42 * t ** 1.6) * (0.55 + 0.45 * sstep(1.0, 0.90, t)), lambda t: 80 - 46 * t),
    anal=(0.415, 0.785, 26, lambda t: 0.150 * sstep(-0.12, 0.32, t) ** 0.8 * (1 - 0.40 * t ** 1.6) * (0.55 + 0.45 * sstep(1.0, 0.88, t)), lambda t: 84 - 50 * t),
    breast=(0.275, -0.020, 0.120, 10, -50, pointed), belly=(0.30, 0.085), eye=(0.5 - 0.140, 0.072, 0.024))

# The powder blue tang: the blue tang's shape, a little deeper, the tail a shallow crescent.
powder_tang = Fish(4, scaled(TANG_TOP, 1.10), scaled(TANG_BOT, 1.10), TANG_WIDE, 0.82, 1.0,
    tail=(0.812, 0.036, 40, crescent),
    back=(0.150, 0.785, 32, lambda t: 0.068 * sstep(-0.05, 0.14, t) * (1 - 0.12 * t) * (0.45 + 0.55 * sstep(1.0, 0.90, t)), lambda t: 68 - 34 * t),
    anal=(0.440, 0.785, 20, lambda t: 0.060 * sstep(-0.08, 0.18, t) * (1 - 0.10 * t) * (0.45 + 0.55 * sstep(1.0, 0.88, t)), lambda t: 64 - 30 * t),
    breast=(0.262, -0.030, 0.135, 8, -52, pointed), belly=(0.30, 0.080), eye=(0.5 - 0.120, 0.074, 0.021))

# The angelfish: deep and squarish; the back and anal fins grow taller rearward and end in round lobes beside the tail.
ANGEL_TOP = [(0, -0.008), (0.012, 0.014), (0.04, 0.052), (0.09, 0.106), (0.16, 0.164), (0.26, 0.212), (0.38, 0.232), (0.50, 0.226),
             (0.61, 0.192), (0.70, 0.130), (0.76, 0.072), (0.80, 0.046), (0.83, 0.046)]
ANGEL_BOT = [(0, -0.022), (0.012, -0.044), (0.04, -0.076), (0.09, -0.118), (0.16, -0.168), (0.26, -0.214), (0.38, -0.238), (0.50, -0.232),
             (0.61, -0.198), (0.70, -0.134), (0.76, -0.074), (0.80, -0.046), (0.83, -0.046)]
ANGEL_WIDE = [(0, 0.014), (0.02, 0.044), (0.06, 0.078), (0.12, 0.108), (0.22, 0.132), (0.34, 0.138), (0.50, 0.118), (0.65, 0.078), (0.76, 0.040), (0.83, 0.026)]
lobe = lambda low, high: (lambda t: (low + (high - low) * sstep(0.0, 0.80, t)) * sstep(-0.10, 0.10, t) * (0.50 + 0.50 * sstep(1.0, 0.90, t)))
regal_angel = Fish(5, ANGEL_TOP, ANGEL_BOT, ANGEL_WIDE, 0.82, 1.0,
    tail=(0.812, 0.044, 40, rounded),
    back=(0.200, 0.800, 34, lobe(0.045, 0.125), lambda t: 72 - 60 * t ** 1.5),
    anal=(0.430, 0.800, 24, lobe(0.060, 0.125), lambda t: 76 - 64 * t ** 1.4),
    breast=(0.265, -0.040, 0.125, 10, -56, paddle), belly=(0.30, 0.105), eye=(0.5 - 0.105, 0.060, 0.022))
bicolor_angel = Fish(6, scaled(ANGEL_TOP, 0.84), scaled(ANGEL_BOT, 0.84), ANGEL_WIDE, 0.82, 0.95,
    tail=(0.812, 0.042, 40, rounded),
    back=(0.200, 0.800, 34, lobe(0.045, 0.100), lambda t: 70 - 56 * t ** 1.5),
    anal=(0.440, 0.800, 24, lobe(0.050, 0.100), lambda t: 74 - 60 * t ** 1.4),
    breast=(0.265, -0.036, 0.125, 10, -56, paddle), belly=(0.30, 0.100), eye=(0.5 - 0.105, 0.054, 0.024))

# The butterflyfish: a disc with a short pointed snout; low fins that round it off.
BFLY_TOP = [(0, -0.030), (0.012, -0.014), (0.045, 0.012), (0.08, 0.058), (0.13, 0.122), (0.20, 0.186), (0.30, 0.236), (0.42, 0.252),
            (0.54, 0.228), (0.64, 0.170), (0.72, 0.100), (0.77, 0.056), (0.80, 0.042), (0.83, 0.042)]
BFLY_BOT = [(0, -0.044), (0.012, -0.060), (0.045, -0.084), (0.08, -0.116), (0.13, -0.160), (0.20, -0.204), (0.30, -0.244), (0.42, -0.258),
            (0.54, -0.234), (0.64, -0.176), (0.72, -0.104), (0.77, -0.058), (0.80, -0.042), (0.83, -0.042)]
butterfly = Fish(7, BFLY_TOP, BFLY_BOT, YTANG_WIDE, 0.82, 1.05,
    tail=(0.812, 0.040, 38, straight),
    back=(0.215, 0.800, 34, lobe(0.050, 0.085), lambda t: 74 - 56 * t ** 1.5),
    anal=(0.440, 0.800, 24, lobe(0.055, 0.085), lambda t: 78 - 60 * t ** 1.4),
    breast=(0.265, -0.030, 0.120, 10, -54, pointed), belly=(0.30, 0.100), eye=(0.5 - 0.115, 0.066, 0.023))

# The barracuda: a long pike of a fish, a seventh as deep as it is long; a long pointed head, a large eye; two small
# back fins far apart (one sheet here, flat to the back between them), the second over the anal fin; a forked tail.
CUDA_TOP = [(0, -0.004), (0.012, 0.004), (0.05, 0.016), (0.10, 0.030), (0.16, 0.044), (0.24, 0.056), (0.34, 0.064), (0.46, 0.066),
            (0.58, 0.060), (0.68, 0.048), (0.76, 0.034), (0.82, 0.024), (0.86, 0.021), (0.89, 0.021)]
CUDA_BOT = [(0, -0.018), (0.012, -0.026), (0.05, -0.036), (0.10, -0.045), (0.16, -0.054), (0.24, -0.064), (0.34, -0.070), (0.46, -0.070),
            (0.58, -0.062), (0.68, -0.050), (0.76, -0.036), (0.82, -0.025), (0.86, -0.021), (0.89, -0.021)]
CUDA_WIDE = [(0, 0.008), (0.02, 0.022), (0.06, 0.042), (0.12, 0.062), (0.22, 0.082), (0.34, 0.090), (0.50, 0.086), (0.65, 0.066), (0.76, 0.042), (0.86, 0.020), (0.89, 0.018)]
forked = lambda v: 0.40 + 0.60 * v ** 1.3
def cuda_back(t):
    first = 0.060 * sstep(0.0, 0.03, t) * max(1 - t / 0.26, 0) ** 0.8
    u = (t - 0.66) / 0.34
    second = 0.064 * sstep(0.0, 0.14, u) * max(1 - u, 0) ** 0.9 if u > 0 else 0.0
    return first + second - 0.008 * (1 - sstep(0.0, 0.01, first + second))       # (between the two: under the skin)
barracuda = Fish(9, CUDA_TOP, CUDA_BOT, CUDA_WIDE, 0.86, 1.0,
    tail=(0.85, 0.019, 34, forked),
    back=(0.395, 0.775, 40, cuda_back, lambda t: 62 - 26 * t),
    anal=(0.665, 0.785, 14, lambda t: 0.058 * sstep(-0.05, 0.16, t) * max(1 - t, 0) ** 0.9, lambda t: 62 - 28 * t),
    breast=(0.265, -0.028, 0.085, 6, -38, pointed), belly=(0.40, 0.050), eye=(0.5 - 0.125, 0.010, 0.017), name='reef8.mesh')

for f in (blue_tang, clownfish, yellow_tang, powder_tang, regal_angel, bicolor_angel, butterfly, barracuda): make(f)
