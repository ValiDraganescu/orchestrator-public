# Makes the Sea Floor's sea horse, in the layout of the fish (make_fish.py, make_reef.py), as kind 11: seahorse0.mesh.
# One unit is its height, from the bottom of its curled tail to its crown. It looks along +x, y is up, its left side is +z.
# Its tail hangs straight down in the model, from (BASE_X, BASE_Y) for TAIL of length, leaning back by LEAN: the shader
# curls it up, or winds it round a kelp's stipe (sbHorseTail, which has the same numbers).
# The fields: where, which way the surface faces, then
#   s      on the tail: how far along it, 0 where it leaves the body ... 1 at its tip (0 elsewhere)
#   h      how far the skin stands out there: 0 in a groove ... 1 on a knob of its bony rings
#   part   8 x 11 + the part: 0 body, head and tail, 2 the back fin, 5 a breast fin, 7 an eye
#   flex   on the tail 1; on a fin: 0 at its root ... 1 at its edge
#   u, v   on the body: how far along it (0 the tail's tip, 0.40 where the tail leaves the body, 0.75 the neck, 1 the
#          snout's tip) and where round it (0 and 1 the belly's keel, 0.5 the back); on a fin: out along a ray, and
#          which ray; on an eye: 0 at the middle of the pupil ... 1 at its rim
# Run it as: python make_seahorse.py <this folder>
import sys, struct, math, numpy as np
out = sys.argv[1]
BASE_X, BASE_Y, TAIL, LEAN = -0.050, 0.400, 0.72, 0.24

def unit(v): return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-12)
def gauss(x, w): return np.exp(-(x / w) ** 2)

class Mesh:
    def __init__(self): self.V = []; self.I = []; self.n = 0
    def add(self, P, T, part, s=0, h=0, flex=0, u=0, v=0, N=None, away=None):
        P = np.asarray(P, float).reshape(-1, 3); T = np.asarray(T, np.int64).reshape(-1, 3)
        if N is None:
            N = np.zeros_like(P); f = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
            for k in range(3): np.add.at(N, T[:, k], f)
            N = unit(N)
        if away is not None and np.sum(N * (P - away)) < 0: N = -N
        n = len(P)
        col = lambda a: np.broadcast_to(np.asarray(a, float).reshape(-1), (n,)).reshape(n, 1)
        self.V.append(np.hstack([P, N, col(s), col(h), col(88 + part), col(flex), col(u), col(v)])); self.I.append(T + self.n); self.n += n
    def skin(self, P, part, s, h, flex, u, v, away):
        """A sheet of rows x columns points, the last column on the first (a tube): one smooth skin."""
        rows, cols = P.shape[:2]
        T = []
        for k in range(rows - 1):
            for j in range(cols - 1):
                p = k * cols + j
                T += [(p, p + 1, p + cols + 1), (p, p + cols + 1, p + cols)]
        flat = P.reshape(-1, 3); T = np.array(T)
        N = np.zeros_like(flat); f = np.cross(flat[T[:, 1]] - flat[T[:, 0]], flat[T[:, 2]] - flat[T[:, 0]])
        for k in range(3): np.add.at(N, T[:, k], f)
        N = N.reshape(rows, cols, 3); N[:, 0] += N[:, -1]; N[:, -1] = N[:, 0]
        self.add(flat, T, part, s, h, flex, u, v, unit(N.reshape(-1, 3)), away)
    def write(self, name):
        V = np.vstack(self.V).astype('<f4'); I = np.vstack(self.I)
        with open(f'{out}/{name}', 'wb') as f:
            f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
        print(f'{name}: {len(I)} triangles, {len(V)} points, x {V[:, 0].min():.3f} to {V[:, 0].max():.3f}, y {V[:, 1].min():.3f} to {V[:, 1].max():.3f}, z {V[:, 2].min():.3f} to {V[:, 2].max():.3f}')

def spline(points, n):
    """n points along the smooth line through the points (Catmull-Rom), evenly spaced; every column is carried along."""
    P = np.asarray(points, float); Q = np.vstack([2 * P[0] - P[1], P, 2 * P[-1] - P[-2]])
    fine = []
    for k in range(len(P) - 1):
        a, b, c, d = Q[k], Q[k + 1], Q[k + 2], Q[k + 3]
        for t in np.linspace(0, 1, 40, endpoint=False):
            fine.append(0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (-a + 3 * b - 3 * c + d) * t ** 3))
    fine.append(P[-1]); fine = np.array(fine)
    run = np.r_[0, np.cumsum(np.linalg.norm(np.diff(fine[:, :2], axis=0), axis=1))]
    at = np.linspace(0, run[-1], n)
    return np.stack([np.interp(at, run, fine[:, k]) for k in range(P.shape[1])], axis=1)

def tube(m, line, sides, relief, u0, u1, cap=(True, True), s=None, flex=0):
    """A skin round a line in the upright plane: line's columns are x, y, half its depth, half its width.
    relief(t, phi) gives how far the skin stands out (as a share of its radius) and how high that is, 0 ... 1."""
    n = len(line); C = np.c_[line[:, 0], line[:, 1], np.zeros(n)]
    T = unit(np.gradient(C, axis=0)); F = np.c_[T[:, 1], -T[:, 0], np.zeros(n)]            # towards the belly side when the line runs upwards
    phi = np.linspace(0, 2 * math.pi, sides + 1)
    P = np.zeros((n, sides + 1, 3)); H = np.zeros((n, sides + 1)); U = np.zeros((n, sides + 1)); V = np.zeros((n, sides + 1))
    for k in range(n):
        t = k / (n - 1)
        out_, high = relief(t, phi)
        P[k] = C[k] + np.outer(np.cos(phi) * line[k, 2] * (1 + out_), F[k]) + np.outer(np.sin(phi) * line[k, 3] * (1 + out_), [0, 0, 1])
        H[k] = high; U[k] = u0 + (u1 - u0) * t; V[k] = phi / (2 * math.pi)
    S = 0 if s is None else np.repeat(s(np.linspace(0, 1, n)), sides + 1)
    m.skin(P, 0, S, H.reshape(-1), flex, U.reshape(-1), V.reshape(-1), C.mean(axis=0))
    for end, k in ((cap[0], 0), (cap[1], n - 1)):
        if not end: continue
        ring = P[k, :-1]; mid = C[k]
        m.add(np.vstack([ring, mid]), [(sides, j, (j + 1) % sides) for j in range(sides)], 0, 0 if s is None else s(np.array([k / (n - 1)]))[0], 0.2, flex, U[k, 0], 0.5,
              away=C[min(max(k + (1 if k == 0 else -1) * 3, 0), n - 1)])
    return C, T, F, P

m = Mesh()

# The trunk, from where the tail leaves it up to the neck: deep before, where the belly is; seven ridges run along it
# (one down the belly's keel, two on each flank, two along the back) and eleven bony rings round it, a knob where a
# ring crosses a ridge, the largest along the back.
RIDGES = np.array([0.0, 0.92, -0.92, 1.85, -1.85, 2.72, -2.72])
def ringed(rings, ridges, wide, back=1.0):
    def relief(t, phi):
        ring = gauss(abs((t * rings) % 1 - 0.5), 0.15)
        d = np.abs((phi[:, None] - ridges[None, :] + math.pi) % (2 * math.pi) - math.pi)
        each = gauss(d, wide); ridge = each.max(axis=1)
        dorsal = np.where(np.abs(np.abs((phi + math.pi) % (2 * math.pi) - math.pi)) > 2.2, back, 1.0)
        return 0.035 * ring + 0.045 * ridge + 0.085 * ring * ridge * dorsal, np.clip(0.42 * ring + 0.42 * ridge + 0.55 * ring * ridge, 0, 1)
    return relief
lean = np.array([-math.sin(LEAN), -math.cos(LEAN)])
trunk = spline([[BASE_X, BASE_Y, 0.085, 0.062], [BASE_X - 0.05 * lean[0], BASE_Y - 0.05 * lean[1], 0.104, 0.068], [-0.008, 0.520, 0.126, 0.078], [0.010, 0.585, 0.135, 0.082],
                [0.002, 0.650, 0.122, 0.075], [-0.019, 0.710, 0.096, 0.062], [-0.037, 0.760, 0.073, 0.050], [-0.038, 0.800, 0.062, 0.044], [-0.020, 0.832, 0.052, 0.038]], 190)
C, T, F, P = tube(m, trunk, 64, ringed(11, RIDGES, 0.16, back=2.3), 0.40, 0.75, cap=(False, True))

# The tail, hanging straight (the shader bends it): four-sided, a ring every fiftieth of the animal's height, tapering.
def tail_relief(t, phi):
    ring = gauss(abs((t * 27) % 1 - 0.5), 0.17)
    square = (np.abs(np.cos(phi)) ** 3.4 + np.abs(np.sin(phi)) ** 3.4) ** (-1 / 3.4) - 1
    d = np.abs((phi[:, None] - np.array([0.785, -0.785, 2.356, -2.356])[None, :] + math.pi) % (2 * math.pi) - math.pi)
    ridge = gauss(d, 0.22).max(axis=1)
    return 0.6 * square + 0.05 * ring + 0.03 * ridge + 0.09 * ring * ridge, np.clip(0.42 * ring + 0.42 * ridge + 0.55 * ring * ridge, 0, 1)
n = 300; u = np.linspace(0, 1, n)
thick = np.interp(u, [0, 0.12, 0.30, 0.60, 0.85, 1.0], [0.085, 0.060, 0.041, 0.025, 0.014, 0.006])
# (the model's tail runs downwards: so that its belly side is still +x, its line is laid upwards and turned over)
line = np.c_[np.full(n, BASE_X), BASE_Y - TAIL * u, thick, thick * np.interp(u, [0, 0.3, 1], [0.73, 0.85, 0.9])]
Cn = np.c_[line[:, 0], line[:, 1], np.zeros(n)]
phi = np.linspace(0, 2 * math.pi, 37)
Pt = np.zeros((n, 37, 3)); H = np.zeros((n, 37)); U = np.zeros((n, 37)); V = np.zeros((n, 37)); S = np.zeros((n, 37))
for k in range(n):
    out_, high = tail_relief(u[k] * (1 - 0.25 * u[k]) / 0.75, phi)
    Pt[k] = Cn[k] + np.outer(np.cos(phi) * line[k, 2] * (1 + out_), [1, 0, 0]) + np.outer(np.sin(phi) * line[k, 3] * (1 + out_), [0, 0, 1])
    H[k] = high; U[k] = 0.40 * (1 - u[k]); V[k] = phi / (2 * math.pi); S[k] = u[k]
m.skin(Pt, 0, S.reshape(-1), H.reshape(-1), 1, U.reshape(-1), V.reshape(-1), Cn.mean(axis=0))
m.add(np.vstack([Pt[-1, :-1], Cn[-1] - [0, 0.004, 0]]), [(36, j, (j + 1) % 36) for j in range(36)], 0, 1, 0.2, 1, 0, 0.5, away=Cn[-5])

# The head: a deep skull with the eyes high on its sides, drawn out before into a long tube of a snout that flares at
# the mouth; warty all over, most on its crown.
def warty(t, phi):
    skull = 1 - np.clip((t - 0.52) / 0.12, 0, 1)
    w = (0.5 + 0.5 * np.sin(t * 61 + 2.3 * np.sin(phi * 3))) * (0.5 + 0.5 * np.sin(phi * 9 + t * 17)) * skull
    brow = gauss(t - 0.36, 0.06) * gauss(np.abs(np.abs(phi) - 1.9 if False else np.abs((phi + math.pi) % (2 * math.pi) - math.pi) - 2.0), 0.35)        # a ridge over each eye
    top = skull * gauss(np.abs((phi + math.pi) % (2 * math.pi) - math.pi) - math.pi, 0.5)
    return 0.07 * w ** 2 * (0.5 + top) + 0.10 * brow + 0.05 * top * gauss(abs((t * 9) % 1 - 0.5), 0.2), np.clip(0.9 * w ** 2 + 0.7 * brow, 0, 1)
head = spline([[-0.096, 0.872, 0.010, 0.010], [-0.086, 0.886, 0.050, 0.038], [-0.030, 0.904, 0.082, 0.058], [0.045, 0.880, 0.083, 0.061], [0.100, 0.838, 0.070, 0.055],
               [0.142, 0.788, 0.045, 0.036], [0.168, 0.742, 0.028, 0.023], [0.188, 0.692, 0.023, 0.020], [0.204, 0.648, 0.023, 0.020], [0.213, 0.624, 0.030, 0.024],
               [0.216, 0.614, 0.027, 0.022]], 150)
# (the head's line runs forwards and down: its skin's "belly side" is its upper side; turn it so 0 is the throat)
Ch = np.c_[head[:, 0], head[:, 1], np.zeros(len(head))]; Th = unit(np.gradient(Ch, axis=0)); Fh = np.c_[Th[:, 1], -Th[:, 0], np.zeros(len(head))]
phi = np.linspace(0, 2 * math.pi, 57); nh = len(head)
Ph = np.zeros((nh, 57, 3)); H = np.zeros((nh, 57)); U = np.zeros((nh, 57)); V = np.zeros((nh, 57))
for k in range(nh):
    t = k / (nh - 1); out_, high = warty(t, phi)
    Ph[k] = Ch[k] + np.outer(np.cos(phi) * head[k, 2] * (1 + out_), Fh[k]) + np.outer(np.sin(phi) * head[k, 3] * (1 + out_), [0, 0, 1])
    H[k] = high; U[k] = 0.75 + 0.25 * t; V[k] = phi / (2 * math.pi)
m.skin(Ph, 0, 0, H.reshape(-1), 0, U.reshape(-1), V.reshape(-1), Ch.mean(axis=0))
for k, inner in ((0, 3), (nh - 1, nh - 4)):
    # (the mouth: a shallow dark hollow at the snout's end)
    mid = Ch[k] + (Th[k] * -0.012 if k else 0)
    m.add(np.vstack([Ph[k, :-1], mid]), [(56, j, (j + 1) % 56) for j in range(56)], 0, 0, 0.0 if k else 0.3, 0, 1.0 if k else 0.75, 0.5, away=Ch[inner])

def cone(m, foot, tip, wide, u, sides=10, high=1.0):
    foot = np.asarray(foot, float); tip = np.asarray(tip, float); t = unit(tip - foot)
    a = unit(np.cross(t, [0.3, 0.2, 0.9])); b = np.cross(t, a)
    P = []; hh = []
    for k, (f, r) in enumerate([(0, 1.0), (0.45, 0.62), (0.8, 0.30)]):
        for j in range(sides):
            w = 2 * math.pi * j / sides
            P.append(foot + (tip - foot) * f + wide * r * (math.cos(w) * a + math.sin(w) * b)); hh.append(high * (0.5 + 0.5 * f))
    P.append(tip); hh.append(high)
    I = []
    for k in range(2):
        for j in range(sides):
            p, q = k * sides + j, k * sides + (j + 1) % sides
            I += [(p, q, q + sides), (p, q + sides, p + sides)]
    I += [(3 * sides, 2 * sides + j, 2 * sides + (j + 1) % sides) for j in range(sides)]
    m.add(P, I, 0, 0, hh, 0, u, 0.5, away=foot - t * wide)

# the crown: a stalk on the back of the skull with five points round its top
foot = np.array([-0.030, 0.972, 0.0]); top = np.array([-0.052, 1.022, 0.0])
crown = np.array([[foot[0] + 0.012, foot[1] - 0.03, 0.030, 0.026], [foot[0], foot[1], 0.024, 0.021], [top[0] + 0.006, top[1] - 0.014, 0.020, 0.018], [top[0], top[1], 0.027, 0.024]])
tube(m, spline(crown, 20), 20, lambda t, phi: (0.10 * (0.5 + 0.5 * np.sin(phi * 5)) * t, np.clip(0.4 + 0.6 * (0.5 + 0.5 * np.sin(phi * 5)) * t, 0, 1)), 0.80, 0.80)
for k in range(5):
    a = 2 * math.pi * k / 5 + 0.3
    d = unit(np.array([math.cos(a), 0.75, math.sin(a) * 0.9]) + [-0.25, 0, 0])
    cone(m, top + d * 0.012, top + d * 0.047, 0.011, 0.80)
cone(m, top, top + [-0.008, 0.02, 0], 0.014, 0.80)
# spines: one on the brow before each eye, one behind each eye, one on each cheek, one on the nose; a row down the neck
for sgn in (1, -1):
    cone(m, [0.085, 0.905, sgn * 0.040], [0.098, 0.948, sgn * 0.052], 0.011, 0.88)
    cone(m, [0.020, 0.930, sgn * 0.045], [0.008, 0.972, sgn * 0.060], 0.012, 0.84)
    cone(m, [0.075, 0.800, sgn * 0.050], [0.066, 0.765, sgn * 0.072], 0.012, 0.86)
    cone(m, [0.010, 0.855, sgn * 0.052], [-0.004, 0.846, sgn * 0.082], 0.010, 0.82)
cone(m, [0.128, 0.848, 0], [0.150, 0.880, 0], 0.012, 0.90)
# (and the knobs of the back stand up as short thorns: one on each of the back's two ridges at every ring of the trunk)
for k in range(11):
    j = int((k + 0.5) / 11 * (len(C) - 1))
    for sgn in (1, -1):
        a = sgn * 2.72
        base = P[j, int(round((a % (2 * math.pi)) / (2 * math.pi) * 64))]
        dirn = unit(-F[j] * 0.9 + np.array([0, 0.25, sgn * 0.35]))
        cone(m, base - dirn * 0.006, base + dirn * (0.020 + 0.012 * math.sin(k * 1.7) ** 2), 0.011, 0.40 + 0.35 * j / (len(C) - 1), sides=8)

# the eyes: balls standing well out of the head, each in a raised socket
for sgn in (1, -1):
    mid = np.array([0.108, 0.836, sgn * 0.050]); look = unit(np.array([0.18, 0.10, sgn * 1.0])); r = 0.030
    a = unit(np.cross(look, [0, 1, 0])); b = np.cross(look, a)
    P_ = []; rr = []; T_ = []
    rings, segs = 14, 32
    for k in range(rings + 1):
        w = 0.62 * math.pi * k / rings
        for j in range(segs):
            g = 2 * math.pi * j / segs
            P_.append(mid + r * (math.cos(w) * look + math.sin(w) * (math.cos(g) * a + math.sin(g) * b))); rr.append(k / rings)
    for k in range(rings):
        for j in range(segs):
            p, q = k * segs + j, k * segs + (j + 1) % segs
            T_ += [(p, q, q + segs), (p, q + segs, p + segs)]
    m.add(P_, T_, 7, 0, 0, 0, rr, 0, away=mid - look * r)

def fan(m, part, roots, tips, rows=7):
    """A fin: a sheet from its roots out to its tips. u: out along a ray; v: which ray; flex: how far out."""
    roots = np.asarray(roots, float); tips = np.asarray(tips, float); n = len(roots)
    P = []; uu = []; vv = []
    for k in range(rows):
        f = k / (rows - 1)
        for j in range(n):
            P.append(roots[j] + (tips[j] - roots[j]) * f); uu.append(f); vv.append(j / (n - 1))
    I = []
    for k in range(rows - 1):
        for j in range(n - 1):
            p = k * n + j; I += [(p, p + 1, p + n + 1), (p, p + n + 1, p + n)]
    m.add(P, I, part, 0, 0, uu, uu, vv)

# the back fin: a fan low on the back, where the trunk narrows to the tail; it is what drives a sea horse
rays = 26; roots = []; tips = []
for j in range(rays):
    f = j / (rays - 1)
    k = int((0.02 + 0.30 * f) * (len(C) - 1))
    root = C[k] - F[k] * trunk[k, 2] * 0.97
    a = math.radians(-128 + 100 * f)                    # the lowest rays point down and back, the highest up and back
    long = 0.105 * (0.62 + 0.38 * math.sin(math.pi * (0.15 + 0.75 * f)))
    roots.append(root); tips.append(root + np.array([-abs(math.cos(a)) - 0.15, math.sin(a), 0]) * long)
fan(m, 2, roots, tips, rows=9)
# a breast fin on each side of the neck, behind the gill cover: a small fan standing out and back
for sgn in (1, -1):
    roots = []; tips = []
    for j in range(12):
        f = j / 11
        root = np.array([-0.028 + 0.012 * f, 0.800 + 0.050 * f, sgn * 0.043])
        a = math.radians(-50 + 100 * f)
        roots.append(root); tips.append(root + np.array([-0.55 * math.cos(a), math.sin(a) * 0.75, sgn * 0.85 * math.cos(a) + sgn * 0.2]) * 0.058)
    fan(m, 5, roots, tips, rows=6)
m.write('seahorse0.mesh')
