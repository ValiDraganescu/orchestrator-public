# Makes the Sea Floor's crab, in the layout of the fish (make_fish.py, make_reef.py), as kind 10: crab0.mesh.
# One unit is the width of its shell. It looks along +x, y is up, its left side is +z; its feet stand on y = 0.
# The fields: where, which way the surface faces, then
#   s      how far along a limb, 0 where it joins the body ... 1 at its tip (0 on the shell)
#   h      on the shell: -1 underneath ... 1 on top
#   part   8 x 10 + the part: 0 shell, 1 walking leg, 2 claw arm, 3 eye stalk, 7 eye
#   limb   which limb: 0 ... 3 the left legs from the front, 4 ... 7 the right, 8 the left claw, 9 the right
#   u, v   on the shell: x and z; on a limb: s and the limb in tenths
# The shader walks the legs and feeds with the claws (sbCrabMove) and paints it (sbReefPaint).
# Run it as: python make_crab.py <this folder>
import sys, struct, math, numpy as np
out = sys.argv[1]

def unit(v): return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-12)

class Mesh:
    def __init__(self): self.V = []; self.I = []; self.n = 0
    def add(self, P, T, part, s=0, h=0, limb=0, u=0, v=0):
        P = np.asarray(P, float); T = np.asarray(T, np.int64).reshape(-1, 3)
        N = np.zeros_like(P); f = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
        for k in range(3): np.add.at(N, T[:, k], f)
        N = unit(N); n = len(P)
        col = lambda a: np.broadcast_to(np.asarray(a, float), (n,)).reshape(n, 1)
        self.V.append(np.hstack([P, N, col(s), col(h), col(80 + part), col(limb), col(u), col(v)])); self.I.append(T + self.n); self.n += n
    def tube(self, path, radius, part, limb, s, sides=7, flat=1.0):
        """A tube along the points of path, so thick at each, closed at both ends; s: how far along the limb each point is."""
        path = np.asarray(path, float); R = np.asarray(radius, float)
        P = []; ss = []
        up = np.array([0.0, 1.0, 0.0])
        for k in range(len(path)):
            t = unit(path[min(k + 1, len(path) - 1)] - path[max(k - 1, 0)])
            a = unit(np.cross(t, up)) if abs(np.dot(t, up)) < 0.95 else unit(np.cross(t, np.array([1.0, 0, 0])))
            b = np.cross(t, a)
            for j in range(sides):
                w = 2 * math.pi * j / sides
                P.append(path[k] + R[k] * (math.cos(w) * a * flat + math.sin(w) * b)); ss.append(s[k])
        T = []
        for k in range(len(path) - 1):
            for j in range(sides):
                p, q = k * sides + j, k * sides + (j + 1) % sides
                T += [(p, q, q + sides), (p, q + sides, p + sides)]
        a = len(P); P.append(path[0]); ss.append(s[0])
        b = len(P); P.append(path[-1]); ss.append(s[-1])
        last = (len(path) - 1) * sides
        T += [(a, (j + 1) % sides, j) for j in range(sides)] + [(b, last + j, last + (j + 1) % sides) for j in range(sides)]
        self.add(P, T, part, ss, 0, limb, ss, limb / 10)
    def ball(self, shape, part, rings=14, segs=28, limb=0):
        """A ball; shape(direction) gives each point of it."""
        P = []; T = []; hh = []
        for k in range(rings + 1):
            a = math.pi * k / rings
            for j in range(segs):
                w = 2 * math.pi * j / segs
                d = np.array([math.sin(a) * math.cos(w), math.cos(a), math.sin(a) * math.sin(w)])
                P.append(shape(d)); hh.append(d[1])
        for k in range(rings):
            for j in range(segs):
                p, q = k * segs + j, k * segs + (j + 1) % segs
                T += [(p, q, q + segs), (p, q + segs, p + segs)]
        P = np.array(P)
        self.add(P, T, part, 0, hh, limb, P[:, 0], P[:, 2])
    def write(self, name):
        V = np.vstack(self.V).astype('<f4'); I = np.vstack(self.I)
        with open(f'{out}/{name}', 'wb') as f:
            f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
        print(f'{name}: {len(I)} triangles, {len(V)} points, x {V[:, 0].min():.3f} to {V[:, 0].max():.3f}, y {V[:, 1].min():.3f} to {V[:, 1].max():.3f}, z {V[:, 2].min():.3f} to {V[:, 2].max():.3f}')

def path(points, radii, each=4):
    """The points joined by straight pieces, each cut into a few: the joints stay sharp, as a crab's are."""
    P = []; R = []; S = []
    points = np.asarray(points, float)
    lengths = [np.linalg.norm(points[k + 1] - points[k]) for k in range(len(points) - 1)]
    total = sum(lengths); done = 0.0
    for k in range(len(points) - 1):
        for j in range(each + (1 if k == len(points) - 2 else 0)):
            t = j / each
            P.append(points[k] + (points[k + 1] - points[k]) * t); R.append(radii[k] + (radii[k + 1] - radii[k]) * t); S.append((done + lengths[k] * t) / total)
        done += lengths[k]
    return P, R, S

m = Mesh()
# the shell: wide, low, broadest a little before its middle, flat underneath, its front edge blunt and its hind edge narrower
def shell(d):
    x, y, z = d
    wide = 0.50 * (1 + 0.16 * x - 0.10 * x * x) * (1 - 0.10 * max(-x, 0) ** 2)
    long = 0.34 if x > 0 else 0.38
    high = 0.150 if y > 0 else 0.085
    # (a ridge round its edge: the top comes down to it steeply)
    edge = 1 - abs(y)
    return np.array([long * x * (1 + 0.06 * edge), 0.245 + high * y * (1 - 0.25 * edge * edge), wide * z * (1 + 0.05 * edge)])
m.ball(shell, 0)
for sgn, base in ((1, 0), (-1, 4)):
    # four walking legs a side: up and out to the knee, down to the last joint, then the pointed foot on the ground
    for k, (x, turn, long) in enumerate([(0.15, 34, 0.92), (0.03, 12, 1.0), (-0.10, -13, 1.0), (-0.22, -38, 0.86)]):
        a = math.radians(turn); d = np.array([math.sin(a), 0, sgn * math.cos(a)])
        root = np.array([x, 0.215, sgn * 0.36])
        pts = [root, root + d * 0.17 * long + [0, 0.05, 0], root + d * 0.42 * long + [0, 0.19, 0], root + d * 0.66 * long + [0, -0.03, 0], root + d * 0.74 * long + [0, -0.215, 0]]
        P, R, S = path(pts, [0.050, 0.048, 0.042, 0.030, 0.006])
        m.tube(P, R, 1, base + k, S, flat=0.8)
    # a claw arm: out to the elbow, in again to the wrist, the hand, and its two fingers
    sh = np.array([0.24, 0.21, sgn * 0.30])
    pts = [sh, [0.44, 0.24, sgn * 0.50], [0.60, 0.21, sgn * 0.36], [0.69, 0.20, sgn * 0.27]]
    P, R, S = path(pts, [0.060, 0.070, 0.062, 0.110])
    m.tube(P, R, 2, 8 + (0 if sgn > 0 else 1), [0.8 * s for s in S])
    for dy, thick in ((-0.030, 0.078), (0.050, 0.058)):          # the fixed finger below, the one that shuts on it above
        P, R, S = path([[0.69, 0.20 + dy, sgn * 0.27], [0.77, 0.195 + 1.2 * dy, sgn * 0.20], [0.83, 0.19 + 0.4 * dy, sgn * 0.13]], [thick, thick * 0.62, 0.006])
        m.tube(P, R, 2, 8 + (0 if sgn > 0 else 1), [0.8 + 0.2 * s for s in S], sides=6)
    # an eye on its stalk
    P, R, S = path([[0.30, 0.31, sgn * 0.12], [0.345, 0.43, sgn * 0.145]], [0.020, 0.016])
    m.tube(P, R, 3, 10, [0 for _ in S], sides=6)
    m.ball(lambda d: np.array([0.35, 0.445, sgn * 0.148]) + 0.034 * d, 7, rings=8, segs=12, limb=10)
m.write('crab0.mesh')
