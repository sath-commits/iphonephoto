/**
 * The lab's colour correction. A film lab balances every frame before printing;
 * without that step, a photo taken under warm room lamps carries the lamp's
 * yellow into every film and they all come out looking the same.
 *
 * This looks at a small copy of the photo, works out the colour of the light
 * from the bright, nearly colourless areas (walls, sheets, paper), and gives
 * back gains that take half of a warm cast out. It only acts on dim scenes, and
 * only on a lamp-coloured cast, so daylight, golden hour and sunsets are left
 * exactly as shot.
 *
 * ios/Engine/Balance.swift is the same code. Change both together.
 */

export type Gains = [number, number, number];

export const NO_BALANCE: Gains = [1, 1, 1];

/** How much of the cast comes out when everything says "room lamp". */
const STRENGTH = 0.5;
/** Scene brightness (APEX Bv) below which a scene counts as dim, and above which it never does. */
const DIM_FULL = 1.5;
const DIM_NONE = 3.5;
/** A cast weaker than this (OKLab chroma) is left alone; by the second value it is fully treated. */
const CAST_MIN = 0.03;
const CAST_FULL = 0.06;
/** Lamp light on a white wall sits around hue 65 to 85. Skin (about 50) and green casts are outside. */
const HUE_LOW: [number, number] = [52, 64];
const HUE_HIGH: [number, number] = [95, 110];

const smoothstep = (a: number, b: number, x: number): number => {
  const t = Math.min(1, Math.max(0, (x - a) / (b - a)));
  return t * t * (3 - 2 * t);
};

const luma = (r: number, g: number, b: number): number => 0.2126 * r + 0.7152 * g + 0.0722 * b;

/** Linear sRGB to OKLab. */
function oklab(r: number, g: number, b: number): [number, number, number] {
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ];
}

const TO_LINEAR = new Float32Array(256);
for (let i = 0; i < 256; i++) {
  const c = i / 255;
  TO_LINEAR[i] = c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

/**
 * Gains for a photo, from a small sRGB copy of it (RGBA bytes, about 64 pixels on the long edge).
 * `brightness` is the scene brightness the camera recorded (EXIF BrightnessValue). Without it
 * there is no telling a lamp-lit room from a sunset, so nothing is changed.
 */
export function balanceGains(rgba: Uint8Array | Uint8ClampedArray, brightness: number | null): Gains {
  if (brightness === null || !Number.isFinite(brightness)) return NO_BALANCE;
  const dim = 1 - smoothstep(DIM_FULL, DIM_NONE, brightness);
  if (dim <= 0) return NO_BALANCE;

  const count = Math.floor(rgba.length / 4);
  let n = 0;
  let sr = 0;
  let sg = 0;
  let sb = 0;
  for (let i = 0; i < count; i++) {
    const R = rgba[i * 4];
    const G = rgba[i * 4 + 1];
    const B = rgba[i * 4 + 2];
    if (Math.max(R, G, B) >= 250) continue; // blown out: the colour is gone
    const r = TO_LINEAR[R];
    const g = TO_LINEAR[G];
    const b = TO_LINEAR[B];
    const [L, A, Bb] = oklab(r, g, b);
    if (L <= 0.5 || Math.hypot(A, Bb) >= 0.1) continue; // bright and nearly colourless only
    n++;
    sr += r;
    sg += g;
    sb += b;
  }
  if (n < count * 0.05) return NO_BALANCE;

  // The colour of the light, at luminance 1.
  const y = luma(sr, sg, sb);
  const e: Gains = [sr / y, sg / y, sb / y];
  const [, ea, eb] = oklab(e[0], e[1], e[2]);
  const cast = Math.hypot(ea, eb);
  const hue = ((Math.atan2(eb, ea) * 180) / Math.PI + 360) % 360;
  const warm = smoothstep(HUE_LOW[0], HUE_LOW[1], hue) * (1 - smoothstep(HUE_HIGH[0], HUE_HIGH[1], hue));
  const s = STRENGTH * dim * warm * smoothstep(CAST_MIN, CAST_FULL, cast);
  if (s <= 0) return NO_BALANCE;

  // Take that share of the cast out, keeping the brightness of the light where it was.
  const g: Gains = [Math.pow(e[0], -s), Math.pow(e[1], -s), Math.pow(e[2], -s)];
  const k = 1 / luma(g[0] * e[0], g[1] * e[1], g[2] * e[2]);
  return [g[0] * k, g[1] * k, g[2] * k];
}

/** Scene brightness from the exposure the camera chose: f-number, shutter time in seconds, ISO. */
export function brightnessFromExposure(fNumber: number, seconds: number, iso: number): number | null {
  if (!(fNumber > 0) || !(seconds > 0) || !(iso > 0)) return null;
  return Math.log2((fNumber * fNumber) / seconds) - Math.log2(iso / 3.125);
}

/**
 * Scene brightness from a JPEG's EXIF block, or null when the file has none
 * (PNG, HEIC, screenshots, photos that passed through a chat app).
 */
export function brightnessFromJpeg(bytes: Uint8Array): number | null {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  if (view.byteLength < 4 || view.getUint16(0) !== 0xffd8) return null;
  let at = 2;
  while (at + 4 <= view.byteLength) {
    const marker = view.getUint16(at);
    if ((marker & 0xff00) !== 0xff00 || marker === 0xffda) return null; // start of the picture data
    const size = view.getUint16(at + 2);
    if (marker === 0xffe1 && size >= 8 && at + 10 <= view.byteLength && view.getUint32(at + 4) === 0x45786966 && view.getUint16(at + 8) === 0) {
      return brightnessFromTiff(view, at + 10, Math.min(view.byteLength, at + 2 + size));
    }
    at += 2 + size;
  }
  return null;
}

function brightnessFromTiff(view: DataView, start: number, end: number): number | null {
  if (start + 8 > end) return null;
  const order = view.getUint16(start);
  if (order !== 0x4949 && order !== 0x4d4d) return null;
  const le = order === 0x4949;
  const u16 = (o: number) => view.getUint16(start + o, le);
  const u32 = (o: number) => view.getUint32(start + o, le);
  const inside = (o: number, n: number) => o >= 0 && start + o + n <= end;

  /** Entries of the directory at `offset`, as tag -> offset of the 12-byte entry. */
  const entries = (offset: number): Map<number, number> => {
    const out = new Map<number, number>();
    if (!inside(offset, 2)) return out;
    const n = u16(offset);
    for (let i = 0; i < n; i++) {
      const o = offset + 2 + i * 12;
      if (!inside(o, 12)) break;
      out.set(u16(o), o);
    }
    return out;
  };
  const rational = (entry: number | undefined, signed: boolean): number | null => {
    if (entry === undefined) return null;
    const o = u32(entry + 8);
    if (!inside(o, 8)) return null;
    const num = signed ? view.getInt32(start + o, le) : u32(o);
    const den = signed ? view.getInt32(start + o + 4, le) : u32(o + 4);
    return den === 0 ? null : num / den;
  };

  const exifAt = entries(u32(4)).get(0x8769);
  if (exifAt === undefined) return null;
  const exif = entries(u32(exifAt + 8));

  const recorded = rational(exif.get(0x9203), true); // BrightnessValue
  if (recorded !== null) return recorded;
  const seconds = rational(exif.get(0x829a), false);
  const fNumber = rational(exif.get(0x829d), false);
  const isoAt = exif.get(0x8827);
  const iso = isoAt === undefined ? null : u16(isoAt + 8);
  if (seconds === null || fNumber === null || iso === null) return null;
  return brightnessFromExposure(fNumber, seconds, iso);
}
