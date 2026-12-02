# Turns Poly Haven glTF rocks into the wallpaper's .mesh files: two uint32 (vertices, indices), then per vertex
# 12 float32 (position, normal, tangent with handedness, uv), then uint32 indices. The rock is centred, sits on
# y = 0 and is scaled so that it reaches 1 from its centre sideways.
import json, struct, sys, os, shutil, subprocess
import numpy as np
out = sys.argv[1]
names = ['moon_rock_02', 'moon_rock_03', 'moon_rock_04', 'moon_rock_06']
CT = {5126: ('f4', 4), 5123: ('u2', 2), 5125: ('u4', 4), 5121: ('u1', 1)}
NC = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}
for n, name in enumerate(names):
    g = json.load(open(f'{name}/{name}_2k.gltf'))
    buf = open(f'{name}/' + g['buffers'][0]['uri'], 'rb').read()
    def acc(i):
        a = g['accessors'][i]; v = g['bufferViews'][a['bufferView']]
        dt, size = CT[a['componentType']]; nc = NC[a['type']]
        off = v.get('byteOffset', 0) + a.get('byteOffset', 0)
        stride = v.get('byteStride', size * nc)
        raw = np.frombuffer(buf, dtype=np.uint8, count=stride * (a['count'] - 1) + size * nc, offset=off)
        if stride == size * nc: return np.frombuffer(raw.tobytes(), dtype=dt).reshape(a['count'], nc).astype(np.float64 if dt == 'f4' else np.int64)
        rows = np.stack([raw[k * stride:k * stride + size * nc] for k in range(a['count'])])
        return np.frombuffer(rows.tobytes(), dtype=dt).reshape(a['count'], nc).astype(np.float64 if dt == 'f4' else np.int64)
    prim = g['meshes'][0]['primitives'][0]
    P = acc(prim['attributes']['POSITION']); N = acc(prim['attributes']['NORMAL']); UV = acc(prim['attributes']['TEXCOORD_0'])
    I = acc(prim['indices']).reshape(-1, 3)
    lo, hi = P.min(0), P.max(0)
    centre = np.array([(lo[0] + hi[0]) / 2, lo[1], (lo[2] + hi[2]) / 2])
    P = P - centre
    reach = np.sqrt(P[:, 0] ** 2 + P[:, 2] ** 2).max()
    P = P / reach
    # tangents, summed over the triangles at each vertex
    T = np.zeros_like(P); B = np.zeros_like(P)
    p0, p1, p2 = P[I[:, 0]], P[I[:, 1]], P[I[:, 2]]
    u0, u1, u2 = UV[I[:, 0]], UV[I[:, 1]], UV[I[:, 2]]
    e1, e2 = p1 - p0, p2 - p0; d1, d2 = u1 - u0, u2 - u0
    det = d1[:, 0] * d2[:, 1] - d2[:, 0] * d1[:, 1]
    det[np.abs(det) < 1e-12] = 1e-12
    t = (e1 * d2[:, 1:2] - e2 * d1[:, 1:2]) / det[:, None]
    b = (e2 * d1[:, 0:1] - e1 * d2[:, 0:1]) / det[:, None]
    for k in range(3): np.add.at(T, I[:, k], t); np.add.at(B, I[:, k], b)
    T = T - N * (N * T).sum(1, keepdims=True)
    T /= np.maximum(np.linalg.norm(T, axis=1, keepdims=True), 1e-9)
    w = np.where((np.cross(N, T) * B).sum(1) < 0, -1.0, 1.0)
    V = np.hstack([P, N, T, w[:, None], UV]).astype('<f4')
    with open(f'{out}/rock{n}.mesh', 'wb') as f:
        f.write(struct.pack('<II', len(V), I.size)); f.write(V.tobytes()); f.write(I.astype('<u4').tobytes())
    shutil.copy(f'{name}/textures/{name}_diff_2k.jpg', f'{out}/rock{n}_diff.jpg')
    subprocess.run(['sips', '-Z', '1024', f'{name}/textures/{name}_nor_gl_2k.jpg', '--out', f'{out}/rock{n}_nor.jpg'], check=True, capture_output=True)
    print(name, len(V), 'vertices', len(I), 'triangles', 'height', round(float(P[:, 1].max()), 2), 'uv', UV.min(0).round(2), UV.max(0).round(2))
