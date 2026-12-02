# Makes the Sea Floor's fishing tackle, in the layout of the fish (make_fish.py, make_reef.py), as kind 8:
#   tackle0.mesh  a bobber: a ball one unit across, its middle at the origin, a short peg under it
#   tackle1.mesh  the line: a thin rod one unit thick... of radius 1, from y = 0 up to y = 1 (drawn as thin and as long as wanted)
#   tackle2.mesh  a hook, one unit long: its eye at the origin, the shank down to the bend at y = -1, the point
#                 coming back up beside it with a barb; and a split shot on the line, 2.6 units above the eye
#   tackle3.mesh  a worm, one unit long: from x = 0, where it is on the hook, to x = 1; `s` (the first field) how far along it
# `part` is 8 x 8 + the part: 1 line, 2 hook, 3 worm, 4 shot, 6 bobber. The shader paints them (sbReefPaint) and
# makes the worm wriggle (sbFishVertex).
# Run it as: python make_tackle.py <this folder>
import sys, struct, math, numpy as np
out = sys.argv[1]

def unit(v): return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-12)

class Mesh:
    def __init__(self): self.V = []; self.I = []; self.n = 0
    def add(self, P, T, part, s=0, u=0, v=0):
        P = np.asarray(P, float); T = np.asarray(T, np.int64).reshape(-1, 3)
        N = np.zeros_like(P); f = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
        for k in range(3): np.add.at(N, T[:, k], f)
        N = unit(N); n = len(P)
        col = lambda a: np.broadcast_to(np.asarray(a, float), (n,)).reshape(n, 1)
        self.V.append(np.hstack([P, N, col(s), col(0), col(64 + part), col(0), col(u), col(v)])); self.I.append(T + self.n); self.n += n
    def tube(self, path, radius, part, sides=8, s=None):
        """A tube along the points of `path`, so thick at each; closed at both ends."""
        path = np.asarray(path, float); R = np.broadcast_to(np.asarray(radius, float), (len(path),))
        P = []; ss = []; uu = []
        up = np.array([0.0, 0.0, 1.0])
        for k in range(len(path)):
            t = unit(path[min(k + 1, len(path) - 1)] - path[max(k - 1, 0)])
            a = unit(np.cross(t, up)) if abs(np.dot(t, up)) < 0.95 else unit(np.cross(t, np.array([1.0, 0, 0])))
            b = np.cross(t, a)
            for j in range(sides):
                w = 2 * math.pi * j / sides
                P.append(path[k] + R[k] * (math.cos(w) * a + math.sin(w) * b)); ss.append(k / (len(path) - 1) if s is None else s[k]); uu.append(k / (len(path) - 1))
        T = []
        for k in range(len(path) - 1):
            for j in range(sides):
                p, q = k * sides + j, k * sides + (j + 1) % sides
                T += [(p, q, q + sides), (p, q + sides, p + sides)]
        a = len(P); P.append(path[0]); ss.append(ss[0]); uu.append(0.0)
        b = len(P); P.append(path[-1]); ss.append(ss[-1]); uu.append(1.0)
        last = (len(path) - 1) * sides
        T += [(a, (j + 1) % sides, j) for j in range(sides)] + [(b, last + j, last + (j + 1) % sides) for j in range(sides)]
        self.add(P, T, part, ss, uu, 0)
    def ball(self, mid, radius, part, rings=12, segs=20, tall=1.0):
        P = []; T = []
        for k in range(rings + 1):
            a = math.pi * k / rings
            for j in range(segs):
                w = 2 * math.pi * j / segs
                P.append(np.asarray(mid, float) + radius * np.array([math.sin(a) * math.cos(w), tall * math.cos(a), math.sin(a) * math.sin(w)]))
        for k in range(rings):
            for j in range(segs):
                p, q = k * segs + j, k * segs + (j + 1) % segs
                T += [(p, q, q + segs), (p, q + segs, p + segs)]
        self.add(P, T, part)
    def write(self, name):
        V = np.vstack(self.V).astype('<f4'); I = np.vstack(self.I)
        with open(f'{out}/{name}', 'wb') as f:
            f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
        print(f'{name}: {len(I)} triangles, {len(V)} points, y {V[:, 1].min():.3f} to {V[:, 1].max():.3f}')

# the bobber: a ball, a little taller than wide, and the peg the line is held by
m = Mesh(); m.ball((0, 0, 0), 0.5, 6, tall=1.12); m.tube([(0, -0.5, 0), (0, -0.86, 0)], [0.07, 0.045], 6); m.write('tackle0.mesh')
# the line
m = Mesh(); m.tube([(0, 0, 0), (0, 1, 0)], 1.0, 1, sides=6); m.write('tackle1.mesh')
# the hook: an eye, the shank, the bend (a little over half a circle), the point with its barb; and the shot above
m = Mesh()
r = 0.20; path = [(0, -0.06, 0), (0, -0.40, 0), (0, -1 + r, 0)]
for k in range(1, 15):
    a = math.pi * 1.12 * k / 14
    path.append((r - r * math.cos(a), -1 + r - r * math.sin(a), 0))
end = np.array(path[-1]); tip = end + np.array([-0.05, 0.26, 0])
path.append(tuple(tip))
thick = [0.034] * (len(path) - 3) + [0.030, 0.022, 0.004]
m.tube(path, thick, 2)
m.tube([tuple(tip + np.array([0.0, -0.05, 0])), tuple(tip + np.array([-0.075, -0.15, 0]))], [0.018, 0.003], 2, sides=5)       # the barb
ring = [(0.05 * math.cos(a), 0.05 * math.sin(a) - 0.01, 0) for a in np.linspace(-math.pi / 2, 1.5 * math.pi, 13)]
m.tube(ring, 0.022, 2, sides=5)                                                                                                # the eye
m.ball((0, 2.6, 0), 0.085, 4, rings=8, segs=12)
m.write('tackle2.mesh')
# the worm: thicker at its saddle a third of the way along, thinner at both ends
m = Mesh()
x = np.linspace(0, 1, 41)
thick = 0.030 * (0.35 + 0.65 * np.sin(np.pi * np.clip(x * 0.96 + 0.02, 0, 1)) ** 0.45) * (1 + 0.28 * np.exp(-((x - 0.30) / 0.07) ** 2))
m.tube(np.c_[x, np.zeros_like(x), np.zeros_like(x)], thick, 3, sides=8, s=x)
m.write('tackle3.mesh')
