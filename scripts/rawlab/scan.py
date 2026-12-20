"""A stand-in for the iPhone app's raw scan (ios/Engine/Scan.swift), for tuning it without a phone.

    python3 scripts/rawlab/scan.py <out dir> photo1.dng photo2.dng ...

For each Apple ProRAW file it writes <name>-phone.jpg (the picture the phone made, which the
file carries) and <name>-scan.jpg (what the app would make from the raw data). Put both
through `node scripts/tune.cjs --in <out dir> --balance off` to see them as films.

The numbers below mirror Scan.Settings. Change them in both places. Needs numpy, pillow,
rawpy and tifffile. On the one file both were run on, this agreed with Apple's own decoder
to about 1%.
"""
import os
import sys

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(__file__))
import dng  # noqa: E402

LUMA = np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
PIVOT = 0.18
SETTINGS = dict(
    local=0.3, offset=0.0, band=(0.25, 0.75), max_lift=1.0, black_share=0.6, black_cap=0.025,
    contrast=1.15, bright=0.9, max_stretch=1.3, knee=0.45, white=0.95, saturation=1.18, keep=0.6)
MIN_LIKENESS, GAIN_RANGE = 0.78, (0.4, 24.0)


def srgb(x):
    return np.where(x <= 0.0031308, 12.92 * x, 1.055 * np.power(np.maximum(x, 1e-9), 1 / 2.4) - 0.055)


def unsrgb(x):
    return np.where(x <= 0.04045, x / 12.92, np.power((x + 0.055) / 1.055, 2.4))


def grid(image, n=64):
    """Mean of each cell of an n by n grid laid over a one-channel image."""
    h, w = image.shape[:2]
    ys, xs = np.linspace(0, h, n + 1).astype(int), np.linspace(0, w, n + 1).astype(int)
    return np.array([[image[ys[i]:ys[i + 1], xs[j]:xs[j + 1]].mean() for j in range(n)] for i in range(n)], dtype=np.float32).ravel()


def ratio(raw, phone, cells):
    return float(np.exp(np.mean(np.log(phone[cells] + 0.001) - np.log(raw[cells] + 0.001))))


def likeness(raw, phone):
    a, b = np.log(raw + 0.004), np.log(phone + 0.004)
    flat_a, flat_b = a.var() * a.size < 1e-6, b.var() * b.size < 1e-6
    if flat_a or flat_b:
        return 1.0 if flat_a and flat_b else 0.0
    return float(np.corrcoef(a, b)[0, 1])


def plan(raw, phone, s=SETTINGS):
    """The per-frame numbers: gain, black, highlight contrast, shoulder length. None if the frame can't be trusted."""
    if raw.max() <= 1e-5:
        return None
    alike = likeness(raw, phone)
    if alike < MIN_LIKENESS:
        return None
    order = np.argsort(phone, kind='stable')
    lo = int(len(order) * s['band'][0])
    hi = max(lo + 1, int(len(order) * s['band'][1]))
    whole, middle = ratio(raw, phone, order), ratio(raw, phone, order[lo:hi])
    gain = min(middle, whole * 2 ** s['max_lift']) * 2 ** s['offset']
    if not GAIN_RANGE[0] <= gain <= GAIN_RANGE[1]:
        return None
    levels = np.sort(np.maximum(raw, 0) * gain)
    level = lambda share: float(levels[min(len(levels) - 1, int(len(levels) * share))])  # noqa: E731
    black = min(s['black_share'] * level(0.005), s['black_cap'])
    high = max(level(0.995) - black, 0) / (1 - black)
    if high > 0:
        high = PIVOT * (high / PIVOT) ** s['contrast']
    highlights = 1.0
    if PIVOT * 1.2 < high < s['bright']:
        highlights = min(s['max_stretch'], np.log(s['bright'] / PIVOT) / np.log(high / PIVOT))
        high = PIVOT * (high / PIVOT) ** highlights
    room, over = s['white'] - s['knee'], max(high, s['white']) - s['knee']
    length = room * over / (over - room) if over > room + 1e-3 else 1e6
    return dict(gain=gain, black=black, contrast=s['contrast'], highlights=highlights, knee=s['knee'], length=length, likeness=alike)


def shoulder(x, knee, length):
    over = np.maximum(x - knee, 0)
    return np.where(x > knee, knee + length * over / (length + over), x)


def render(light, p, s=SETTINGS):
    """The base render: the same sums as the filmBase kernel."""
    x = np.maximum(light, 0) * p['gain']
    x = np.maximum(x - p['black'], 0) / (1 - p['black'])
    l = np.maximum(x @ LUMA, 1e-6)
    power = np.where(l > PIVOT, p['contrast'] * p['highlights'], p['contrast']) - 1.0
    x = x * np.power(l / PIVOT, power)[..., None]
    mx = np.maximum(x.max(axis=2, keepdims=True), 1e-6)
    each = shoulder(x, p['knee'], p['length'])
    kept = x * (shoulder(mx, p['knee'], p['length']) / mx)
    y = each * (1 - s['keep']) + kept * s['keep']
    yl = (y @ LUMA)[..., None]
    return np.clip(yl + (y - yl) * s['saturation'], 0, 1)


def save(image, path, edge=1600):
    picture = Image.fromarray((srgb(image) * 255 + 0.5).astype(np.uint8))
    picture.thumbnail((edge, edge), Image.LANCZOS)
    picture.save(path, quality=95)


if __name__ == '__main__':
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for path in sys.argv[2:]:
        name = os.path.splitext(os.path.basename(path))[0]
        light, phone, info = dng.load(path, local=SETTINGS['local'])
        if phone is None:
            print(name, 'has no picture from the phone inside, skipped')
            continue
        p = plan(grid(light @ LUMA), grid(unsrgb(phone.astype(np.float32) / 255) @ LUMA))
        if p is None:
            print(name, 'not trusted: the app would use the phone\'s picture')
            continue
        save(render(light, p), f'{out}/{name}-scan.jpg')
        Image.fromarray(phone).save(f'{out}/{name}-phone.jpg', quality=95)
        print(name, ' '.join('%s %.3f' % (k, min(v, 99)) for k, v in p.items()))
