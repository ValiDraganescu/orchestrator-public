# Makes the Sea Floor's fish, a neon tetra (Paracheirodon innesi): fish0.mesh, and the finer fish1.mesh for those
# close to the eye, whose eyes stand out of the head.
# One unit long, nose at x = +0.5, the tips of the tail at x = -0.5; y up, z to its left side.
# In the layout of the plants (make_plants.py), the fields put to other uses:
#   anchor: (how far back from the nose, 0 ... 1; where round the body, -1 belly ... +1 back; which part)
#           parts: 0 body, 1 tail fin, 2 back fin, 3 anal fin, 4 belly fins, 5 breast fins, 6 the little fatty fin,
#           7 an eye (fish1 only; phase: 0 at its middle ... 1 at its rim)
#   along:  how freely it flutters (a fin's edge 1, its foot 0)
#   phase:  along a fin's rays, 0 at its foot ... 1 at its edge
#   tissue: across a fin, from ray to ray
# The colours are all painted by the shader (sbFishFragment) from these.
# Run it as: python make_fish.py <this folder>
import sys, struct, math, numpy as np
out = sys.argv[1]

def unit(v): return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-12)

def curve(points, s):
    """A smooth line through the points (Catmull-Rom), read at s."""
    P = np.array(points, float); x, y = P[:, 0], P[:, 1]
    s = np.atleast_1d(np.asarray(s, float)); r = np.zeros_like(s)
    for n, v in enumerate(s):
        k = int(np.clip(np.searchsorted(x, v) - 1, 0, len(x) - 2))
        t = (v - x[k]) / (x[k + 1] - x[k])
        m0 = (y[k + 1] - y[max(k - 1, 0)]) / (x[k + 1] - x[max(k - 1, 0)]) * (x[k + 1] - x[k])
        m1 = (y[min(k + 2, len(x) - 1)] - y[k]) / (x[min(k + 2, len(x) - 1)] - x[k]) * (x[k + 1] - x[k])
        r[n] = (2 * t ** 3 - 3 * t ** 2 + 1) * y[k] + (t ** 3 - 2 * t ** 2 + t) * m0 + (-2 * t ** 3 + 3 * t ** 2) * y[k + 1] + (t ** 3 - t ** 2) * m1
    return r

# how deep the body is along its length, how wide for its depth, and how far its middle sags (the belly is fuller than the back)
DEPTH = [(0, 0.016), (0.02, 0.052), (0.05, 0.090), (0.10, 0.138), (0.17, 0.186), (0.25, 0.224), (0.33, 0.240), (0.42, 0.232),
         (0.52, 0.196), (0.62, 0.150), (0.70, 0.112), (0.76, 0.092), (0.80, 0.086)]
WIDE = [(0, 0.70), (0.06, 0.62), (0.16, 0.54), (0.33, 0.47), (0.55, 0.40), (0.72, 0.30), (0.80, 0.16)]
def depth(s): return curve(DEPTH, s) * 1.14
def wide(s): return curve(WIDE, s) * depth(s)
def middle(s): return -0.016 * np.sin(np.pi * np.clip(np.atleast_1d(np.asarray(s, float)) / 0.80, 0, 1)) ** 1.3 + 0.004


def top(s): return float(middle(s)[0] + 0.5 * depth(s)[0])
def bottom(s): return float(middle(s)[0] - 0.5 * depth(s)[0])
def flank(s, y):
    """How far out the body's side is at height y, a distance s back from the nose."""
    d = float(depth(s)[0]); w = float(wide(s)[0]); c = float(middle(s)[0])
    cy = min(max((y - c) / (0.5 * d), -1), 1); cz = math.sqrt(max(1 - cy * cy, 0))
    return 0.5 * w * cz ** 0.85 * (1 - 0.10 * max(cy, 0))
EYE = (0.405, 0.013, 0.036)        # where an eye is on the side of the head, and how large (as sbFishFragment paints it)

def make(name, S, A, fine):
    V = []; I = []
    def add(P, N, T, part, s, h, flex, u, v):
        """Points (with normals, or None to work them out); triangles T; and the fields above."""
        P = np.asarray(P, float); T = np.asarray(T, np.int64).reshape(-1, 3)
        if N is None:
            N = np.zeros_like(P); f = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
            for k in range(3): np.add.at(N, T[:, k], f)
            N = unit(N)
        n = len(P); base = sum(len(x) for x in V)
        col = lambda a: np.broadcast_to(np.asarray(a, float), (n,)).reshape(n, 1)
        V.append(np.hstack([P, np.asarray(N, float), col(s), col(h), col(part), col(flex), col(u), col(v)]))
        I.append(T + base)

    # the body: rings from the nose to the root of the tail
    P = []; ss = []; hh = []
    for k, s in enumerate(S):
        d = float(depth(s)[0]); w = float(wide(s)[0]); c = float(middle(s)[0])
        for j in range(A):
            a = 2 * math.pi * (j + 0.5) / A
            # a little flatter-sided than an ellipse, and narrower along the back than the belly
            cy, cz = math.sin(a), math.cos(a)
            P.append((0.5 - s, c + 0.5 * d * cy, 0.5 * w * math.copysign(abs(cz) ** 0.85, cz) * (1 - 0.10 * max(cy, 0))))
            ss.append(s); hh.append(cy)
    T = []
    for k in range(len(S) - 1):
        for j in range(A):
            p, q = k * A + j, k * A + (j + 1) % A
            T += [(p, q + A, q), (p, p + A, q + A)]
    nose = len(P); P.append((0.5 + 0.004, float(middle(0)[0]), 0)); ss.append(0); hh.append(0)
    T += [(nose, j, (j + 1) % A) for j in range(A)]
    end = len(P); P.append((0.5 - 0.805, float(middle(0.8)[0]), 0)); ss.append(0.805); hh.append(0)
    T += [(end, (len(S) - 1) * A + (j + 1) % A, (len(S) - 1) * A + j) for j in range(A)]
    add(P, None, T, 0, ss, hh, 0, 0, 0)

    def fin(part, feet, tips, rows=3):
        """A fin as a sheet: from its feet (points on the body) out to its tips, ray by ray."""
        feet = np.array(feet, float); tips = np.array(tips, float)
        if fine:        # twice the rays, between each two
            t = np.linspace(0, len(feet) - 1, 2 * len(feet) - 1)
            feet = np.stack([np.interp(t, np.arange(len(feet)), feet[:, k]) for k in range(3)], 1)
            tips = np.stack([np.interp(t, np.arange(len(tips)), tips[:, k]) for k in range(3)], 1)
            rows = rows * 2 - 1
        R = len(feet)
        P = []; ss = []; uu = []; vv = []
        for r in range(R):
            for k in range(rows):
                u = k / (rows - 1); p = feet[r] * (1 - u) + tips[r] * u
                P.append(p); ss.append(0.5 - p[0]); uu.append(u); vv.append(r / (R - 1))
        T = []
        for r in range(R - 1):
            for k in range(rows - 1):
                p = r * rows + k; T += [(p, p + rows, p + rows + 1), (p, p + rows + 1, p + 1)]
        add(P, None, T, part, ss, 0, uu, uu, vv)

    # the tail fin: a fan of rays from the root, forked, the lobes a little rounded
    feet = []; tips = []
    for v in np.linspace(-1, 1, 11):
        foot = np.array([0.5 - 0.79, float(middle(0.8)[0]) + 0.040 * 1.14 * v, 0.0])
        ang = math.radians(40) * v
        reach = 0.075 + 0.150 * abs(v) ** 1.25 - 0.030 * max(abs(v) - 0.85, 0) / 0.15
        feet.append(foot); tips.append(foot + reach * np.array([-math.cos(ang), math.sin(ang), 0.0]))
    fin(1, feet, tips, rows=4)
    # the back fin: its first rays the longest, raked back
    feet = []; tips = []
    for k, t in enumerate(np.linspace(0, 1, 6)):
        s = 0.415 + 0.115 * t; foot = np.array([0.5 - s, top(s) - 0.004, 0.0])
        reach = 0.118 * (1 - 0.68 * t ** 1.2) * (0.80 if k == 0 else 1); ang = math.radians(58 - 20 * t)
        feet.append(foot); tips.append(foot + reach * np.array([-math.cos(ang), math.sin(ang), 0.0]))
    fin(2, feet, tips)
    # the little fatty fin between the back fin and the tail
    s0 = 0.665
    fin(6, [(0.5 - s0, top(s0) - 0.003, 0), (0.5 - s0 - 0.022, top(s0 + 0.022) - 0.003, 0)],
        [(0.5 - s0 - 0.024, top(s0) + 0.022, 0), (0.5 - s0 - 0.034, top(s0 + 0.022) + 0.014, 0)], rows=2)
    # the anal fin: long along the belly's rear half
    feet = []; tips = []
    for k, t in enumerate(np.linspace(0, 1, 8)):
        s = 0.505 + 0.205 * t; foot = np.array([0.5 - s, bottom(s) + 0.004, 0.0])
        reach = 0.092 * (1 - 0.66 * t ** 0.9) * (0.75 if k == 0 else 1); ang = math.radians(62 - 22 * t)
        feet.append(foot); tips.append(foot + reach * np.array([-math.cos(ang), -math.sin(ang), 0.0]))
    fin(3, feet, tips)
    # the belly fins and the breast fins, a pair of each
    for sgn in (-1, 1):
        s = 0.405; feet = []; tips = []
        for t in np.linspace(0, 1, 4):
            foot = np.array([0.5 - s - 0.022 * t, bottom(s + 0.022 * t) + 0.006, sgn * 0.012])
            reach = 0.070 * (1 - 0.5 * t); ang = math.radians(48 - 16 * t)
            feet.append(foot); tips.append(foot + reach * np.array([-math.cos(ang), -math.sin(ang) * 0.95, sgn * 0.30 * math.sin(ang)]))
        fin(4, feet, tips)
        s = 0.215; feet = []; tips = []
        d = float(depth(s)[0]); c = float(middle(s)[0])
        for t in np.linspace(0, 1, 5):
            y = c - 0.5 * d * (0.50 + 0.16 * t)
            foot = np.array([0.5 - s - 0.004 * t, y, sgn * flank(s + 0.004 * t, y) * 0.96])
            reach = 0.088 * (1 - 0.45 * t); ang = math.radians(14 + 34 * t)
            feet.append(foot); tips.append(foot + reach * np.array([-math.cos(ang), -math.sin(ang) * 0.75, sgn * 0.62 * math.sin(ang) + sgn * 0.10]))
        fin(5, feet, tips)
        if fine:        # an eye: a low dome standing out of the side of the head
            ex, ey, er = EYE; rings, segs = 7, 20
            P = [(ex, ey, sgn * (flank(0.5 - ex, ey) + 0.011))]; uu = [0.0]
            for k in range(1, rings + 1):
                r = k / rings
                for j in range(segs):
                    a = 2 * math.pi * j / segs; x = ex + er * r * math.cos(a); y = ey + er * r * math.sin(a)
                    P.append((x, y, sgn * (flank(0.5 - x, y) + 0.011 * (1 - r * r) ** 0.8 - 0.0015 * r ** 8))); uu.append(r)
            T = [(0, 1 + j, 1 + (j + 1) % segs) for j in range(segs)]
            for k in range(rings - 1):
                for j in range(segs):
                    p = 1 + k * segs + j; q = 1 + k * segs + (j + 1) % segs
                    T += [(p, p + segs, q + segs), (p, q + segs, q)]
            T = np.array(T)
            if sgn < 0: T = T[:, ::-1]
            P = np.array(P)
            add(P, None, T, 7, 0.5 - P[:, 0], 0, 0, uu, 0)

    V = np.vstack(V).astype('<f4'); I = np.vstack(I)
    # every normal away from the fish's middle line (the fins' either way: they are seen from both sides)
    body = V[:, 8] < 0.5
    away = V[:, 0:3] - np.c_[V[:, 0], middle(0.5 - V[:, 0]), np.zeros(len(V))]
    flip = body & (np.einsum('ij,ij->i', V[:, 3:6], away) < 0)
    V[flip, 3:6] *= -1
    with open(f'{out}/{name}', 'wb') as f:
        f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
    print(f'{name}: {len(I)} triangles, {len(V)} points, from x {V[:, 0].min():.3f} to {V[:, 0].max():.3f}, y {V[:, 1].min():.3f} to {V[:, 1].max():.3f}, z to {V[:, 2].max():.3f}')

make('fish0.mesh', np.array([0, 0.012, 0.03, 0.055, 0.085, 0.12, 0.16, 0.21, 0.27, 0.33, 0.40, 0.47, 0.54, 0.61, 0.68, 0.74, 0.80]), 12, False)
make('fish1.mesh', np.r_[0, 0.005, np.linspace(0.012, 0.80, 44)], 28, True)
