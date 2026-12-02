import json, struct, numpy as np
CT = {5126: ('<f4', 4), 5123: ('<u2', 2), 5125: ('<u4', 4), 5121: ('u1', 1), 5122: ('<i2', 2), 5120: ('i1', 1)}
NC = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4, 'MAT4': 16}
def load(path):
    b = open(path, 'rb').read()
    magic, ver, length = struct.unpack('<III', b[:12])
    off = 12; chunks = {}
    while off < length:
        n, t = struct.unpack('<II', b[off:off + 8]); chunks[t] = b[off + 8:off + 8 + n]; off += 8 + n
    return json.loads(chunks[0x4E4F534A]), chunks.get(0x004E4942, b'')
def acc(g, bin_, i):
    a = g['accessors'][i]; v = g['bufferViews'][a['bufferView']]
    dt, size = CT[a['componentType']]; nc = NC[a['type']]
    off = v.get('byteOffset', 0) + a.get('byteOffset', 0); stride = v.get('byteStride') or size * nc
    if stride == size * nc: arr = np.frombuffer(bin_, dtype=dt, count=a['count'] * nc, offset=off).reshape(a['count'], nc)
    else:
        raw = np.frombuffer(bin_, dtype=np.uint8, count=stride * (a['count'] - 1) + size * nc, offset=off)
        idx = (np.arange(a['count'])[:, None] * stride + np.arange(size * nc)[None, :])
        arr = np.frombuffer(raw[idx].tobytes(), dtype=dt).reshape(a['count'], nc)
    arr = arr.astype(np.float64)
    if a.get('normalized'):
        arr = arr / {5121: 255.0, 5123: 65535.0, 5120: 127.0, 5122: 32767.0}[a['componentType']]
    return arr
def image(g, bin_, i):
    im = g['images'][i]; v = g['bufferViews'][im['bufferView']]
    return bin_[v.get('byteOffset', 0):v.get('byteOffset', 0) + v['byteLength']], im.get('mimeType')
