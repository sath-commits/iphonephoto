"""Reads an Apple ProRAW DNG the way the app's decoder would be asked to: linear
light, the file's baseline exposure, and a chosen share of Apple's local tone map."""
import struct, io
import numpy as np, rawpy, tifffile
from PIL import Image

def tags(path):
    out = {}
    with tifffile.TiffFile(path) as t:
        p0 = t.pages[0]
        for tag in p0.tags.values(): out[tag.name] = tag.value
        out['_sub'] = []
        for sp in (p0.pages or []):
            out['_sub'].append({tg.name: tg.value for tg in sp.tags.values()} | {'_codes': {tg.code: tg.value for tg in sp.tags.values()}})
        out['_codes'] = {tg.code: tg.value for tg in p0.tags.values()}
    return out

def rational(v):
    return v[0] / v[1] if isinstance(v, tuple) else float(v)

def gain_map(tg):
    raw = None
    for s in tg['_sub']:
        if 52525 in s['_codes']: raw = s['_codes'][52525]
    if raw is None and 52525 in tg['_codes']: raw = tg['_codes'][52525]
    if raw is None: return None
    b = bytes(raw)
    v, h = struct.unpack('>II', b[:8])
    sv, sh, ov, oh = struct.unpack('>dddd', b[8:40])
    n, = struct.unpack('>I', b[40:44])
    w = struct.unpack('>5f', b[44:64])
    g = np.frombuffer(b[64:64 + 4 * v * h * n], dtype='>f4').reshape(v, h, n).astype(np.float32)
    return dict(v=v, h=h, sv=sv, sh=sh, ov=ov, oh=oh, n=n, w=w, g=g)

def apply_gain(lin, gm, amount):
    """lin: upright HxWx3 linear. The map is stored in the sensor's own orientation,
    so the caller passes the map already turned to match."""
    H, W, _ = lin.shape
    g = gm['g']; V, Hh, N = g.shape
    mn = lin.min(axis=2); mx = lin.max(axis=2)
    w = gm['w']
    x = np.clip(w[0]*lin[...,0] + w[1]*lin[...,1] + w[2]*lin[...,2] + w[3]*mn + w[4]*mx, 0, 1)
    yy = (np.arange(H, dtype=np.float32) + 0.5) / H
    xx = (np.arange(W, dtype=np.float32) + 0.5) / W
    fy = np.clip((yy - gm['ov']) / gm['sv'], 0, V - 1); fx = np.clip((xx - gm['oh']) / gm['sh'], 0, Hh - 1)
    y0 = np.floor(fy).astype(int); y1 = np.minimum(y0 + 1, V - 1); ty = (fy - y0)[:, None]
    x0 = np.floor(fx).astype(int); x1 = np.minimum(x0 + 1, Hh - 1); tx = (fx - x0)[None, :]
    fn = np.clip(x * N - 0.5, 0, N - 1); n0 = np.floor(fn).astype(int); n1 = np.minimum(n0 + 1, N - 1); tn = fn - n0
    def at(yi, xi, ni): return g[yi[:, None], xi[None, :], ni]
    def plane(ni):
        return (at(y0, x0, ni) * (1 - ty) * (1 - tx) + at(y0, x1, ni) * (1 - ty) * tx
                + at(y1, x0, ni) * ty * (1 - tx) + at(y1, x1, ni) * ty * tx)
    gain = plane(n0) * (1 - tn) + plane(n1) * tn
    gain = np.power(np.maximum(gain, 1e-4), amount)
    return lin * gain[..., None]

def orient(arr, orientation):
    """Turns a sensor-oriented array upright."""
    if orientation == 6: return np.rot90(arr, -1)
    if orientation == 8: return np.rot90(arr, 1)
    if orientation == 3: return np.rot90(arr, 2)
    return arr

def load(path, half=True, local=0.0):
    tg = tags(path)
    r = rawpy.imread(path)
    rgb = r.postprocess(gamma=(1, 1), no_auto_bright=True, output_bps=16, use_camera_wb=True,
                        output_color=rawpy.ColorSpace.sRGB, highlight_mode=rawpy.HighlightMode.Clip,
                        half_size=False, user_flip=0)
    lin = rgb.astype(np.float32) / 65535
    if half: lin = (lin[0::2, 0::2] + lin[1::2, 0::2] + lin[0::2, 1::2] + lin[1::2, 1::2]) / 4
    be = rational(tg.get('BaselineExposure', 0.0)) if 'BaselineExposure' in tg else 0.0
    # The raw values stay as stored (white at 1). Apple's local tone map is looked up
    # on the values after the file's baseline exposure, which is how the file means it.
    gm = gain_map(tg)
    if gm is not None and local > 0: lin = apply_gain(lin * (2.0 ** be), gm, local) / (2.0 ** be)
    lin = orient(lin, tg.get('Orientation', 1))
    thumb = None
    try:
        t = r.extract_thumb()
        if t.format == rawpy.ThumbFormat.JPEG:
            im = Image.open(io.BytesIO(t.data)).convert('RGB')
            thumb = orient(np.asarray(im), tg.get('Orientation', 1))
    except Exception: pass
    return np.ascontiguousarray(lin), thumb, dict(be=be, gm=gm, model=tg.get('Model'), orientation=tg.get('Orientation', 1))

if __name__ == '__main__':
    import sys
    lin, thumb, info = load(sys.argv[1])
    gm = info['gm']
    print(info['model'], lin.shape, 'BE', info['be'], 'thumb', None if thumb is None else thumb.shape)
    if gm: print('gain map', gm['v'], gm['h'], gm['n'], 'weights', gm['w'], 'spacing', gm['sv'], gm['sh'], 'origin', gm['ov'], gm['oh'], 'gain range', gm['g'].min(), gm['g'].max(), 'mean', gm['g'].mean())
