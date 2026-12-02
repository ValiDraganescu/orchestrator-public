# Makes the lighter far-away versions of the scanned meshes from the full ones:
# rockN_far.mesh, coralN_far.mesh and coralN_tiny.mesh (the stony corals, 0 to 5). Needs numpy and meshoptimizer.
# A scan's surface is cut into patches for its pictures. The thinning here keeps every triangle inside one patch
# (it moves points along the cuts, never across them), so the pictures still fit the lighter mesh. The rough kind of
# thinning, which ignores the cuts, is no use: it crumples the shape and scrambles the pictures.
import sys, struct, numpy as np, meshoptimizer
d = sys.argv[1]
def read(path):
    b = open(path, 'rb').read(); vc, ic = struct.unpack('<II', b[:8])
    V = np.frombuffer(b, dtype='<f4', count=vc * 12, offset=8).reshape(vc, 12)
    I = np.frombuffer(b, dtype='<u4', count=ic, offset=8 + vc * 48)
    return V, I
def lighter(V, I, triangles, path, error=0.12):
    dest = np.zeros(I.size, dtype=np.uint32)
    n = meshoptimizer.simplify(dest, np.ascontiguousarray(I), np.ascontiguousarray(V[:, :3]), target_index_count=triangles * 3, target_error=error)
    J = dest[:n]; used = np.unique(J); remap = np.zeros(len(V), dtype=np.uint32); remap[used] = np.arange(len(used), dtype=np.uint32)
    with open(path, 'wb') as f:
        f.write(struct.pack('<II', len(used), J.size)); f.write(V[used].astype('<f4').tobytes()); f.write(remap[J].astype('<u4').tobytes())
    return J.size // 3
for n in range(4):
    V, I = read(f'{d}/rock{n}.mesh'); print('rock', n, len(I) // 3, '->', lighter(V, I, 700, f'{d}/rock{n}_far.mesh'))
#        staghorn, brain, cauliflower, lettuce, finger, maze: the branching ones need more to keep their branches
far =  [9000, 3000, 6000, 4000, 5000, 3000]
tiny = [1200,  400,  800, 1500, 1500,  400]
for n in range(6):
    V, I = read(f'{d}/coral{n}.mesh')
    print('coral', n, len(I) // 3, '->', lighter(V, I, far[n], f'{d}/coral{n}_far.mesh'), lighter(V, I, tiny[n], f'{d}/coral{n}_tiny.mesh', 1.0))

# The smallest version of all, coralN_speck.mesh, for a coral a few dozen pixels wide: about 250 triangles.
# For a scan the points are joined by place first, so the shape survives; the pictures no longer fit such a mesh,
# so every point is given one and the same place in them, the scan's middling tone. A made animal (6 to 9) is just thinned roughly.
from PIL import Image
def speck(V, I, path, n):
    P = np.ascontiguousarray(V[:, :3])
    if n < 6:
        uniq, first, inv = np.unique(np.round(P / 1e-5).astype(np.int64), axis=0, return_index=True, return_inverse=True)
        W = np.ascontiguousarray(inv.ravel()[I].astype(np.uint32)); WP = np.ascontiguousarray(P[first])
        dest = np.zeros(W.size, dtype=np.uint32)
        k = meshoptimizer.simplify(dest, W, WP, target_index_count=250 * 3, target_error=1.0)
        J = first[dest[:k]]
        im = np.asarray(Image.open(f'{d}/coral{n}_diff.jpg').convert('L'), dtype=np.float32)
        uv = V[:, 10:12]; lum = im[np.clip((uv[:, 1] % 1 * im.shape[0]).astype(int), 0, im.shape[0] - 1), np.clip((uv[:, 0] % 1 * im.shape[1]).astype(int), 0, im.shape[1] - 1)]
        mid = np.argsort(lum)[int(len(lum) * 0.6)]
    else:
        dest = np.zeros(I.size, dtype=np.uint32)
        k = meshoptimizer.simplify_sloppy(dest, np.ascontiguousarray(I), P, target_index_count=300 * 3, target_error=1.0)
        J = dest[:k]
    used = np.unique(J); remap = np.zeros(len(V), dtype=np.uint32); remap[used] = np.arange(len(used), dtype=np.uint32)
    out = V[used].astype('<f4').copy()
    if n < 6: out[:, 10:12] = V[mid, 10:12]
    with open(path, 'wb') as f:
        f.write(struct.pack('<II', len(used), J.size)); f.write(out.tobytes()); f.write(remap[J].astype('<u4').tobytes())
    return J.size // 3
for n in range(10):
    V, I = read(f'{d}/coral{n}.mesh' if n < 6 else f'{d}/coral{n}_tiny.mesh'); print('speck', n, speck(V, I, f'{d}/coral{n}_speck.mesh', n))
