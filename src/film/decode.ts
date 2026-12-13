/**
 * Stage 1 (CPU half): turn a user file into pixels.
 * JPEG and PNG go through the browser's decoder. HEIC uses the browser's
 * decoder where it exists (Safari) and a WebAssembly build of libheif elsewhere.
 * EXIF orientation is applied during decode, so everything downstream sees an
 * upright image. Nothing here touches the network.
 */

export interface Decoded {
  /** Full-resolution, upright bitmap. Close it when done; it is large. */
  bitmap: ImageBitmap;
  width: number;
  height: number;
}

function looksLikeHeic(file: Blob & { name?: string }, head: Uint8Array): boolean {
  if (/image\/hei[cf]/i.test(file.type)) return true;
  if (file.name && /\.hei[cf]$/i.test(file.name)) return true;
  // ISO BMFF: bytes 4..8 are 'ftyp', then a brand.
  if (head.length >= 12 && head[4] === 0x66 && head[5] === 0x74 && head[6] === 0x79 && head[7] === 0x70) {
    const brand = String.fromCharCode(head[8], head[9], head[10], head[11]);
    return ['heic', 'heix', 'hevc', 'hevx', 'mif1', 'msf1', 'heim', 'heis'].includes(brand);
  }
  return false;
}

async function nativeDecode(blob: Blob): Promise<ImageBitmap> {
  // 'from-image' applies EXIF orientation. 'default' colour conversion maps wide-gamut
  // (Display P3) iPhone files into sRGB, which is what the pipeline assumes.
  return createImageBitmap(blob, { imageOrientation: 'from-image', premultiplyAlpha: 'none' });
}

export async function decodeFile(file: Blob & { name?: string }): Promise<Decoded> {
  const head = new Uint8Array(await file.slice(0, 16).arrayBuffer());
  let bitmap: ImageBitmap;
  try {
    bitmap = await nativeDecode(file);
  } catch (err) {
    if (!looksLikeHeic(file, head)) {
      throw new Error("This file type isn't supported. Use a JPEG, PNG or HEIC photo.");
    }
    // Loaded only when needed, so JPEG users never download the decoder.
    const { heicTo } = await import('heic-to');
    const png = await heicTo({ blob: file, type: 'image/png' });
    bitmap = await nativeDecode(png);
  }
  return { bitmap, width: bitmap.width, height: bitmap.height };
}

/** High-quality downscale so the long edge is at most `maxEdge`. Returns the input if already small enough. */
export async function downscale(bitmap: ImageBitmap, maxEdge: number): Promise<ImageBitmap> {
  const long = Math.max(bitmap.width, bitmap.height);
  if (long <= maxEdge) return bitmap;
  const scale = maxEdge / long;
  const w = Math.max(1, Math.round(bitmap.width * scale));
  const h = Math.max(1, Math.round(bitmap.height * scale));
  try {
    return await createImageBitmap(bitmap, { resizeWidth: w, resizeHeight: h, resizeQuality: 'high' });
  } catch {
    // Older Safari ignores or rejects resize options; a 2D canvas does the same job.
    const c = document.createElement('canvas');
    c.width = w;
    c.height = h;
    const ctx = c.getContext('2d')!;
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(bitmap, 0, 0, w, h);
    return createImageBitmap(c);
  }
}
