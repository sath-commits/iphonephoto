/**
 * Streaming baseline JPEG encoder (4:2:0).
 *
 * Why this exists: iOS Safari cannot allocate a 2D canvas much bigger than
 * about 16 megapixels, so a 48MP export can't go through canvas.toBlob there.
 * This encoder takes the image as horizontal strips, so the full frame never
 * has to exist as one buffer.
 *
 * Feed strips top to bottom with write(). Every strip except the last must be
 * a multiple of 16 rows tall.
 */

// prettier-ignore
const ZIGZAG = [
  0, 1, 5, 6, 14, 15, 27, 28, 2, 4, 7, 13, 16, 26, 29, 42, 3, 8, 12, 17, 25, 30, 41, 43, 9, 11, 18, 24, 31, 40, 44, 53,
  10, 19, 23, 32, 39, 45, 52, 54, 20, 22, 33, 38, 46, 51, 55, 60, 21, 34, 37, 47, 50, 56, 59, 61, 35, 36, 48, 49, 57, 58, 62, 63,
];
// prettier-ignore
const QT_LUMA = [
  16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
  18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99,
];
// prettier-ignore
const QT_CHROMA = [
  17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
];
const DC_LUMA_COUNTS = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];
const DC_CHROMA_COUNTS = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0];
const DC_VALUES = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const AC_LUMA_COUNTS = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d];
// prettier-ignore
const AC_LUMA_VALUES = [
  0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81,
  0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18,
  0x19, 0x1a, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
  0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75,
  0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99,
  0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
  0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2, 0xe3, 0xe4, 0xe5,
  0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
];
const AC_CHROMA_COUNTS = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77];
// prettier-ignore
const AC_CHROMA_VALUES = [
  0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08,
  0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25,
  0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47,
  0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74,
  0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97,
  0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba,
  0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe2, 0xe3, 0xe4,
  0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
];

interface Huff {
  code: Uint16Array;
  len: Uint8Array;
}

function buildHuff(counts: number[], values: number[]): Huff {
  const code = new Uint16Array(256);
  const len = new Uint8Array(256);
  let c = 0;
  let k = 0;
  for (let bits = 1; bits <= 16; bits++) {
    for (let i = 0; i < counts[bits - 1]; i++) {
      code[values[k]] = c;
      len[values[k]] = bits;
      k++;
      c++;
    }
    c <<= 1;
  }
  return { code, len };
}

const CHUNK = 1 << 22;

export class JpegStreamEncoder {
  private chunks: Uint8Array[] = [];
  private cur = new Uint8Array(CHUNK);
  private pos = 0;
  private bitAcc = 0;
  private bitCount = 0;

  private qLuma = new Uint8Array(64); // zigzag order, for the header
  private qChroma = new Uint8Array(64);
  private fLuma = new Float32Array(64); // natural order, folded with DCT scaling
  private fChroma = new Float32Array(64);
  private dcL = buildHuff(DC_LUMA_COUNTS, DC_VALUES);
  private dcC = buildHuff(DC_CHROMA_COUNTS, DC_VALUES);
  private acL = buildHuff(AC_LUMA_COUNTS, AC_LUMA_VALUES);
  private acC = buildHuff(AC_CHROMA_COUNTS, AC_CHROMA_VALUES);

  private block = new Float32Array(64);
  private zz = new Int32Array(64);
  private cb = new Float32Array(64);
  private cr = new Float32Array(64);
  private prevY = 0;
  private prevCb = 0;
  private prevCr = 0;
  private rowsWritten = 0;

  constructor(
    readonly width: number,
    readonly height: number,
    quality = 92,
  ) {
    if (width > 65535 || height > 65535) throw new Error('Image is too large for JPEG.');
    const q = Math.max(1, Math.min(100, Math.round(quality)));
    const scale = q < 50 ? Math.floor(5000 / q) : 200 - q * 2;
    const aasf = [1.0, 1.387039845, 1.306562965, 1.175875602, 1.0, 0.785694958, 0.5411961, 0.275899379];
    for (let i = 0; i < 64; i++) {
      const l = Math.max(1, Math.min(255, Math.floor((QT_LUMA[i] * scale + 50) / 100)));
      const c = Math.max(1, Math.min(255, Math.floor((QT_CHROMA[i] * scale + 50) / 100)));
      this.qLuma[ZIGZAG[i]] = l;
      this.qChroma[ZIGZAG[i]] = c;
      const f = aasf[i >> 3] * aasf[i & 7] * 8;
      this.fLuma[i] = 1 / (l * f);
      this.fChroma[i] = 1 / (c * f);
    }
    this.writeHeaders();
  }

  /** Append `rows` rows of RGBA pixels (width * rows * 4 bytes). */
  write(rgba: Uint8Array | Uint8ClampedArray, rows: number): void {
    const last = this.rowsWritten + rows >= this.height;
    if (!last && rows % 16 !== 0) throw new Error('Strip height must be a multiple of 16.');
    const W = this.width;
    const block = this.block;
    const cb = this.cb;
    const cr = this.cr;
    for (let my = 0; my < rows; my += 16) {
      for (let mx = 0; mx < W; mx += 16) {
        cb.fill(0);
        cr.fill(0);
        // Four luma blocks, with chroma averaged 2x2 as we go.
        for (let by = 0; by < 2; by++) {
          for (let bx = 0; bx < 2; bx++) {
            for (let y = 0; y < 8; y++) {
              let sy = my + by * 8 + y;
              if (sy >= rows) sy = rows - 1; // replicate the last row
              const rowOff = sy * W;
              const cRow = (by * 4 + (y >> 1)) * 8 + bx * 4;
              for (let x = 0; x < 8; x++) {
                let sx = mx + bx * 8 + x;
                if (sx >= W) sx = W - 1; // replicate the last column
                const p = (rowOff + sx) * 4;
                const r = rgba[p];
                const g = rgba[p + 1];
                const b = rgba[p + 2];
                block[y * 8 + x] = 0.299 * r + 0.587 * g + 0.114 * b - 128;
                const ci = cRow + (x >> 1);
                cb[ci] += -0.168736 * r - 0.331264 * g + 0.5 * b;
                cr[ci] += 0.5 * r - 0.418688 * g - 0.081312 * b;
              }
            }
            this.prevY = this.encodeBlock(block, this.fLuma, this.prevY, this.dcL, this.acL);
          }
        }
        for (let i = 0; i < 64; i++) {
          cb[i] *= 0.25;
          cr[i] *= 0.25;
        }
        this.prevCb = this.encodeBlock(cb, this.fChroma, this.prevCb, this.dcC, this.acC);
        this.prevCr = this.encodeBlock(cr, this.fChroma, this.prevCr, this.dcC, this.acC);
      }
    }
    this.rowsWritten += rows;
  }

  finish(): Blob {
    if (this.rowsWritten !== this.height) {
      throw new Error(`JPEG encoder got ${this.rowsWritten} rows, expected ${this.height}.`);
    }
    // Pad the last byte with ones, then EOI.
    if (this.bitCount > 0) this.bits((1 << (8 - this.bitCount)) - 1, 8 - this.bitCount);
    this.byte(0xff);
    this.byte(0xd9);
    this.chunks.push(this.cur.subarray(0, this.pos));
    return new Blob(this.chunks as BlobPart[], { type: 'image/jpeg' });
  }

  // AAN forward DCT, quantize, then Huffman-code one 8x8 block.
  private encodeBlock(d: Float32Array, fq: Float32Array, prevDc: number, dc: Huff, ac: Huff): number {
    for (let o = 0; o < 64; o += 8) {
      const d0 = d[o], d1 = d[o + 1], d2 = d[o + 2], d3 = d[o + 3], d4 = d[o + 4], d5 = d[o + 5], d6 = d[o + 6], d7 = d[o + 7];
      const t0 = d0 + d7, t7 = d0 - d7, t1 = d1 + d6, t6 = d1 - d6, t2 = d2 + d5, t5 = d2 - d5, t3 = d3 + d4, t4 = d3 - d4;
      let t10 = t0 + t3, t11 = t1 + t2, t12 = t1 - t2;
      const t13 = t0 - t3;
      d[o] = t10 + t11;
      d[o + 4] = t10 - t11;
      const z1 = (t12 + t13) * 0.707106781;
      d[o + 2] = t13 + z1;
      d[o + 6] = t13 - z1;
      t10 = t4 + t5;
      t11 = t5 + t6;
      t12 = t6 + t7;
      const z5 = (t10 - t12) * 0.382683433;
      const z2 = 0.5411961 * t10 + z5;
      const z4 = 1.306562965 * t12 + z5;
      const z3 = t11 * 0.707106781;
      const z11 = t7 + z3, z13 = t7 - z3;
      d[o + 5] = z13 + z2;
      d[o + 3] = z13 - z2;
      d[o + 1] = z11 + z4;
      d[o + 7] = z11 - z4;
    }
    for (let o = 0; o < 8; o++) {
      const d0 = d[o], d1 = d[o + 8], d2 = d[o + 16], d3 = d[o + 24], d4 = d[o + 32], d5 = d[o + 40], d6 = d[o + 48], d7 = d[o + 56];
      const t0 = d0 + d7, t7 = d0 - d7, t1 = d1 + d6, t6 = d1 - d6, t2 = d2 + d5, t5 = d2 - d5, t3 = d3 + d4, t4 = d3 - d4;
      let t10 = t0 + t3, t11 = t1 + t2, t12 = t1 - t2;
      const t13 = t0 - t3;
      d[o] = t10 + t11;
      d[o + 32] = t10 - t11;
      const z1 = (t12 + t13) * 0.707106781;
      d[o + 16] = t13 + z1;
      d[o + 48] = t13 - z1;
      t10 = t4 + t5;
      t11 = t5 + t6;
      t12 = t6 + t7;
      const z5 = (t10 - t12) * 0.382683433;
      const z2 = 0.5411961 * t10 + z5;
      const z4 = 1.306562965 * t12 + z5;
      const z3 = t11 * 0.707106781;
      const z11 = t7 + z3, z13 = t7 - z3;
      d[o + 40] = z13 + z2;
      d[o + 24] = z13 - z2;
      d[o + 8] = z11 + z4;
      d[o + 56] = z11 - z4;
    }
    const zz = this.zz;
    for (let i = 0; i < 64; i++) zz[ZIGZAG[i]] = Math.round(d[i] * fq[i]);

    // DC: difference from the previous block of the same component.
    const diff = zz[0] - prevDc;
    if (diff === 0) {
      this.bits(dc.code[0], dc.len[0]);
    } else {
      const cat = 32 - Math.clz32(diff < 0 ? -diff : diff);
      this.bits(dc.code[cat], dc.len[cat]);
      this.bits(diff < 0 ? (diff - 1) & ((1 << cat) - 1) : diff, cat);
    }
    // AC: run-length of zeros plus magnitude.
    let end = 63;
    while (end > 0 && zz[end] === 0) end--;
    let run = 0;
    for (let i = 1; i <= end; i++) {
      const v = zz[i];
      if (v === 0) {
        run++;
        continue;
      }
      while (run > 15) {
        this.bits(ac.code[0xf0], ac.len[0xf0]);
        run -= 16;
      }
      const cat = 32 - Math.clz32(v < 0 ? -v : v);
      const sym = (run << 4) | cat;
      this.bits(ac.code[sym], ac.len[sym]);
      this.bits(v < 0 ? (v - 1) & ((1 << cat) - 1) : v, cat);
      run = 0;
    }
    if (end !== 63) this.bits(ac.code[0], ac.len[0]);
    return zz[0];
  }

  private bits(value: number, count: number): void {
    this.bitAcc = (this.bitAcc << count) | value;
    this.bitCount += count;
    while (this.bitCount >= 8) {
      const b = (this.bitAcc >>> (this.bitCount - 8)) & 0xff;
      this.byte(b);
      if (b === 0xff) this.byte(0);
      this.bitCount -= 8;
    }
    this.bitAcc &= (1 << this.bitCount) - 1;
  }

  private byte(b: number): void {
    if (this.pos === CHUNK) {
      this.chunks.push(this.cur);
      this.cur = new Uint8Array(CHUNK);
      this.pos = 0;
    }
    this.cur[this.pos++] = b;
  }

  private word(w: number): void {
    this.byte((w >> 8) & 0xff);
    this.byte(w & 0xff);
  }

  private writeHeaders(): void {
    this.word(0xffd8); // SOI
    this.word(0xffe0); // APP0 / JFIF
    this.word(16);
    for (const c of [0x4a, 0x46, 0x49, 0x46, 0]) this.byte(c);
    this.word(0x0101);
    this.byte(0);
    this.word(1);
    this.word(1);
    this.byte(0);
    this.byte(0);

    this.word(0xffdb); // DQT
    this.word(132);
    this.byte(0);
    for (let i = 0; i < 64; i++) this.byte(this.qLuma[i]);
    this.byte(1);
    for (let i = 0; i < 64; i++) this.byte(this.qChroma[i]);

    this.word(0xffc0); // SOF0, 8-bit, three components, luma sampled 2x2
    this.word(17);
    this.byte(8);
    this.word(this.height);
    this.word(this.width);
    this.byte(3);
    for (const [id, sampling, table] of [
      [1, 0x22, 0],
      [2, 0x11, 1],
      [3, 0x11, 1],
    ]) {
      this.byte(id);
      this.byte(sampling);
      this.byte(table);
    }

    const tables: [number, number[], number[]][] = [
      [0x00, DC_LUMA_COUNTS, DC_VALUES],
      [0x10, AC_LUMA_COUNTS, AC_LUMA_VALUES],
      [0x01, DC_CHROMA_COUNTS, DC_VALUES],
      [0x11, AC_CHROMA_COUNTS, AC_CHROMA_VALUES],
    ];
    this.word(0xffc4); // DHT
    this.word(2 + tables.reduce((n, t) => n + 17 + t[2].length, 0));
    for (const [id, counts, values] of tables) {
      this.byte(id);
      for (const c of counts) this.byte(c);
      for (const v of values) this.byte(v);
    }

    this.word(0xffda); // SOS
    this.word(12);
    this.byte(3);
    this.byte(1);
    this.byte(0x00);
    this.byte(2);
    this.byte(0x11);
    this.byte(3);
    this.byte(0x11);
    this.byte(0);
    this.byte(0x3f);
    this.byte(0);
  }
}
