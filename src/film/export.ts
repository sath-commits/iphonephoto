import { JpegStreamEncoder } from './jpeg';
import type { FilmPipeline, RenderSettings } from './pipeline';

export interface PixelRect {
  x: number;
  y: number;
  w: number;
  h: number;
}

export interface ExportOptions {
  /** JPEG quality, 1..100. */
  quality?: number;
  /** Force the strip encoder even when a full-size canvas is available (testing). */
  forceEncoder?: boolean;
  /** Pretend MAX_TEXTURE_SIZE is this small, to exercise tiling (testing). */
  maxTextureSize?: number;
  onProgress?: (fraction: number) => void;
}

export interface ExportResult {
  blob: Blob;
  width: number;
  height: number;
  tiles: number;
  path: 'canvas' | 'encoder';
}

/** Extra pixels rendered around each tile so the stage 2 blur has real neighbours at seams. */
const PAD = 32;
const TILE_W = 2048;
const TILE_H = 1024; // strips are this tall; must be a multiple of 16 for the encoder

/** Returns a 2D context only if the browser can really back a canvas of this size. */
function tryCanvas(w: number, h: number): CanvasRenderingContext2D | null {
  try {
    const c = document.createElement('canvas');
    c.width = w;
    c.height = h;
    const ctx = c.getContext('2d');
    if (!ctx) return null;
    // Oversized canvases on iOS silently draw nothing. Probe the far corner.
    ctx.fillStyle = '#fff';
    ctx.fillRect(w - 1, h - 1, 1, 1);
    return ctx.getImageData(w - 1, h - 1, 1, 1).data[3] === 255 ? ctx : null;
  } catch {
    return null;
  }
}

const nextFrame = () => new Promise<void>((r) => setTimeout(r, 0));

/**
 * Render `frame` (a region of `full`, in full-resolution pixels) through the
 * pipeline at 1:1 and encode it as a JPEG.
 *
 * The frame is rendered as a grid of tiles no larger than the GPU's
 * MAX_TEXTURE_SIZE, a strip of tiles at a time. Each finished strip goes
 * straight to the output (a canvas when the browser can hold one that big,
 * otherwise the streaming encoder), so memory stays flat.
 */
export async function exportJpeg(
  pipeline: FilmPipeline,
  full: ImageBitmap,
  frame: PixelRect,
  settings: RenderSettings,
  opts: ExportOptions = {},
): Promise<ExportResult> {
  const quality = opts.quality ?? 92;
  const maxTex = Math.min(pipeline.maxTextureSize, opts.maxTextureSize ?? Infinity);
  const tileW = Math.max(64, Math.min(TILE_W, maxTex - 2 * PAD));
  const tileH = Math.max(16, Math.min(TILE_H, (maxTex - 2 * PAD) & ~15));

  const ctx = opts.forceEncoder ? null : tryCanvas(frame.w, frame.h);
  const encoder = ctx ? null : new JpegStreamEncoder(frame.w, frame.h, quality);

  pipeline.beginExport(
    settings,
    { x: frame.x / full.width, y: frame.y / full.height, w: frame.w / full.width, h: frame.h / full.height },
    frame.w / frame.h,
  );

  const strip = new Uint8ClampedArray(frame.w * Math.min(tileH, frame.h) * 4);
  const scratch = new Uint8Array(tileW * tileH * 4);
  const cut = document.createElement('canvas');
  const cutCtx = cut.getContext('2d', { alpha: false })!;
  cutCtx.imageSmoothingEnabled = false;
  const rows = Math.ceil(frame.h / tileH);
  const cols = Math.ceil(frame.w / tileW);
  let tiles = 0;

  // The progress callback may throw to stop a batch; the GPU targets are handed back either way.
  try {
    for (let ry = 0; ry < rows; ry++) {
      const iy = ry * tileH;
      const ih = Math.min(tileH, frame.h - iy);
      for (let cx = 0; cx < cols; cx++) {
        const ix = cx * tileW;
        const iw = Math.min(tileW, frame.w - ix);
        // Pad the tile, but never past the frame: the frame edge is a real edge.
        const px0 = Math.max(0, ix - PAD);
        const py0 = Math.max(0, iy - PAD);
        const px1 = Math.min(frame.w, ix + iw + PAD);
        const py1 = Math.min(frame.h, iy + ih + PAD);
        const pw = px1 - px0;
        const ph = py1 - py0;

        // Cut the tile out with a 2D canvas. Cropping with createImageBitmap(bitmap, x, y, w, h)
        // reads the wrong region in Chromium when the photo carries an EXIF rotation.
        if (cut.width !== pw || cut.height !== ph) {
          cut.width = pw;
          cut.height = ph;
        }
        cutCtx.drawImage(full, frame.x + px0, frame.y + py0, pw, ph, 0, 0, pw, ph);
        pipeline.renderTile(settings, cut, pw, ph, ix - px0, iy - py0, iw, ih, px0, py0, frame.w, frame.h, scratch);

        // Copy the tile's rows into the strip.
        for (let y = 0; y < ih; y++) {
          const src = y * iw * 4;
          strip.set(scratch.subarray(src, src + iw * 4), (y * frame.w + ix) * 4);
        }
        tiles++;
      }

      if (ctx) {
        ctx.putImageData(new ImageData(strip.subarray(0, frame.w * ih * 4), frame.w, ih), 0, iy);
      } else {
        encoder!.write(strip, ih);
      }
      opts.onProgress?.((ry + 1) / rows);
      await nextFrame(); // let the progress bar paint
    }
  } finally {
    pipeline.endExport();
    cut.width = cut.height = 0;
  }

  let blob: Blob;
  if (ctx) {
    blob = await new Promise<Blob>((resolve, reject) =>
      ctx.canvas.toBlob((b) => (b ? resolve(b) : reject(new Error('JPEG encoding failed.'))), 'image/jpeg', quality / 100),
    );
    ctx.canvas.width = ctx.canvas.height = 0; // release the backing store now
  } else {
    blob = encoder!.finish();
  }
  return { blob, width: frame.w, height: frame.h, tiles, path: ctx ? 'canvas' : 'encoder' };
}

/** Largest centred 3:2 (or 2:3 for portrait) rectangle, in whole pixels. */
export function cropRect(width: number, height: number, crop32: boolean): PixelRect {
  if (!crop32) return { x: 0, y: 0, w: width, h: height };
  const landscape = width >= height;
  const ratio = landscape ? 3 / 2 : 2 / 3;
  let w = width;
  let h = Math.round(w / ratio);
  if (h > height) {
    h = height;
    w = Math.round(h * ratio);
  }
  return { x: Math.floor((width - w) / 2), y: Math.floor((height - h) / 2), w, h };
}
