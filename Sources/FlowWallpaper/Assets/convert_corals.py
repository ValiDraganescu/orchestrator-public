# Turns Smithsonian coral scans (GLB) into the wallpaper's .mesh files and pictures.
# Each coral gets a near mesh and a far one (fewer triangles), in the rocks' layout: two uint32 (vertices, indices),
# then per vertex 12 float32 (position, normal, tangent with handedness, uv), then uint32 indices. The coral is turned
# the way it grows, centred, set on y = 0 and scaled to reach 1 from its centre sideways. Its colour picture is the
# scan's with the scan's shading (occlusion) multiplied in; its normal picture is the scan's.
import sys, io, struct, math, numpy as np, meshoptimizer
from PIL import Image
import glb
out = sys.argv[1]
#          file           near    far   turn about x (degrees)  normal picture size
corals = [('staghorn',    40000,  7000,   0, 2048),
          ('brain',       30000,  5000,   0, 2048),
          ('cauliflower', 36000,  6000,   0, 2048),
          ('lettuce',     24000,  4000, -68, 1024),
          ('finger',      20000,  4000,   0, 1024),
          ('maze',        30000,  5000,   0, 2048)]

def simplify(P, I, target):
    dest = np.zeros(I.size, dtype=np.uint32)
    n = meshoptimizer.simplify(dest, I.astype(np.uint32).ravel(), P.astype(np.float32), target_index_count=target * 3, target_error=0.08)
    return dest[:n].reshape(-1, 3)

def write(path, P, N, UV, I):
    used = np.unique(I); remap = np.full(len(P), -1, dtype=np.int64); remap[used] = np.arange(len(used))
    P, N, UV, I = P[used], N[used], UV[used], remap[I]
    T = np.zeros_like(P); B = np.zeros_like(P)
    p0, p1, p2 = P[I[:, 0]], P[I[:, 1]], P[I[:, 2]]; u0, u1, u2 = UV[I[:, 0]], UV[I[:, 1]], UV[I[:, 2]]
    e1, e2 = p1 - p0, p2 - p0; d1, d2 = u1 - u0, u2 - u0
    det = d1[:, 0] * d2[:, 1] - d2[:, 0] * d1[:, 1]; det[np.abs(det) < 1e-12] = 1e-12
    t = (e1 * d2[:, 1:2] - e2 * d1[:, 1:2]) / det[:, None]; b = (e2 * d1[:, 0:1] - e1 * d2[:, 0:1]) / det[:, None]
    for k in range(3): np.add.at(T, I[:, k], t); np.add.at(B, I[:, k], b)
    T = T - N * (N * T).sum(1, keepdims=True); T /= np.maximum(np.linalg.norm(T, axis=1, keepdims=True), 1e-9)
    w = np.where((np.cross(N, T) * B).sum(1) < 0, -1.0, 1.0)
    V = np.hstack([P, N, T, w[:, None], UV]).astype('<f4')
    with open(path, 'wb') as f:
        f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
    return len(V), len(I)

for n, (name, near, far, turn, nsize) in enumerate(corals):
    g, b = glb.load(name + '.glb'); prim = g['meshes'][0]['primitives'][0]
    P = glb.acc(g, b, prim['attributes']['POSITION']); N = glb.acc(g, b, prim['attributes']['NORMAL']); UV = glb.acc(g, b, prim['attributes']['TEXCOORD_0'])
    I = glb.acc(g, b, prim['indices']).astype(np.int64).reshape(-1, 3)
    a = math.radians(turn); R = np.array([[1, 0, 0], [0, math.cos(a), -math.sin(a)], [0, math.sin(a), math.cos(a)]])
    P = P @ R.T; N = N @ R.T
    lo, hi = P.min(0), P.max(0)
    P = P - np.array([(lo[0] + hi[0]) / 2, lo[1], (lo[2] + hi[2]) / 2])
    P = P / np.sqrt(P[:, 0] ** 2 + P[:, 2] ** 2).max()
    N = N / np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
    a1 = write(f'{out}/coral{n}.mesh', P, N, UV, simplify(P, I, near))
    a2 = write(f'{out}/coral{n}_far.mesh', P, N, UV, simplify(P, I, far))
    m = g['materials'][0]
    def tex(i): return Image.open(io.BytesIO(glb.image(g, b, g['textures'][i]['source'])[0])).convert('RGB')
    colour = tex(m['pbrMetallicRoughness']['baseColorTexture']['index']).resize((1024, 1024), Image.LANCZOS)
    if 'occlusionTexture' in m:
        ao = np.asarray(tex(m['occlusionTexture']['index']).resize((1024, 1024), Image.LANCZOS).convert('L'), dtype=np.float32) / 255
        colour = Image.fromarray((np.asarray(colour, dtype=np.float32) * (0.35 + 0.65 * ao[:, :, None])).clip(0, 255).astype(np.uint8))
    colour.save(f'{out}/coral{n}_diff.jpg', quality=90)
    tex(m['normalTexture']['index']).resize((nsize, nsize), Image.LANCZOS).save(f'{out}/coral{n}_nor.jpg', quality=92)
    print(name, 'near', a1[1] // 3, 'far', a2[1] // 3, 'triangles; height', round(float(P[:, 1].max()), 2))
