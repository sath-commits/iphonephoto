import { balanceGains, brightnessFromJpeg, NO_BALANCE, type Gains } from './film/balance';
import { decodeFile, downscale } from './film/decode';
import { cropRect, exportJpeg, type ExportOptions, type ExportResult } from './film/export';
import { ALL_LOOKS, LOOKS, lookById, type Look } from './film/looks';
import { ALL_STAGES, DEFAULT_ADJUST, FilmPipeline, type Adjust, type RenderSettings, type Stages } from './film/pipeline';
import { fitsInZip, zipStore } from './zip';

const PREVIEW_MAX_EDGE = 2048;
const MAX_DPR = 3;
const HOLD_DELAY_MS = 140;

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const app = $('app');
const stageEl = $('stage');
const canvas = $<HTMLCanvasElement>('view');
const fileInput = $<HTMLInputElement>('file');
const exportBtn = $<HTMLButtonElement>('export');
const exportOneBtn = $<HTMLButtonElement>('export-one');
const stripEl = $('strip');
const blurbEl = $('blurb');
const toastEl = $('toast');
const resultEl = $('result');
const cancelBtn = $<HTMLButtonElement>('busy-cancel');
const cropInput = $<HTMLInputElement>('crop');
const badge = $('badge');
const busy = $('busy');
const busyText = $('busy-text');
const progress = $('progress');
const errorEl = $('error');
const meta = $('meta');

const params = new URLSearchParams(location.search);

interface State {
  look: Look;
  adjust: Adjust;
  stages: Stages;
  crop32: boolean;
  hold: boolean;
  file: (Blob & { name?: string }) | null;
  fullW: number;
  fullH: number;
  /** The colour correction for the photo on screen. */
  balance: Gains;
}

type PhotoFile = Blob & { name?: string };

/** One photo in the batch. The look and slider settings are shared by all of them. */
interface Item {
  file: PhotoFile;
  name: string;
  thumb: string | null;
  thumbFailed: boolean;
  /** Exported since the settings last changed. */
  done: boolean;
  el: HTMLElement | null;
}

const items: Item[] = [];
let current = -1;

const state: State = {
  look: lookById(params.get('look') ?? LOOKS[0].id),
  adjust: { ...DEFAULT_ADJUST },
  stages: { ...ALL_STAGES },
  crop32: false,
  hold: false,
  file: null,
  fullW: 0,
  fullH: 0,
  balance: NO_BALANCE,
};

// ?stages=soften,tone turns on only the listed stages. ?debug shows the toggles.
if (params.has('stages')) {
  const on = new Set((params.get('stages') ?? '').split(',').filter(Boolean));
  for (const k of Object.keys(state.stages) as (keyof Stages)[]) state.stages[k] = on.has(k);
}

let pipeline: FilmPipeline;
try {
  pipeline = new FilmPipeline(canvas);
} catch (err) {
  showError(err instanceof Error ? err.message : String(err));
  throw err;
}

// ------------------------------------------------------------------ rendering

function settings(): RenderSettings {
  return { look: state.look, adjust: state.adjust, stages: state.stages, showOriginal: state.hold, balance: state.balance };
}

function frame() {
  return cropRect(state.fullW, state.fullH, state.crop32);
}

let lastRenderMs = 0;
let queued = false;
let exporting = false; // the export borrows the GPU targets; the preview waits

// Slider moves must show up in under 100 ms on any phone. A full-quality frame is timed
// whenever one is drawn. If this GPU needs longer than FRAME_BUDGET_MS for it, the preview
// drops to a lower resolution while a slider is moving and sharpens again on release.
const FRAME_BUDGET_MS = 60;
const DRAFT_TARGET_MS = 25;
let fullFrameMs = 0;
let draftScale = 1;
let dragging = false;
let settleTimer = 0;

function renderNow(timed = false): void {
  if (!pipeline.hasSource || exporting) return;
  const t0 = performance.now();
  const f = frame();
  pipeline.renderPreview(
    settings(),
    { x: f.x / state.fullW, y: f.y / state.fullH, w: f.w / state.fullW, h: f.h / state.fullH },
    draftScale < 1,
  );
  if (timed || debugOn) {
    pipeline.sync(); // waits for the GPU; only done when measuring
    lastRenderMs = performance.now() - t0;
    if (timed) fullFrameMs = lastRenderMs;
    updateDebugReadout();
  }
}

/** A slider moved. Draw fast now, at full quality once the finger lifts. */
function renderInteractive(): void {
  if (!dragging) {
    dragging = true;
    if (fullFrameMs > FRAME_BUDGET_MS) {
      draftScale = Math.max(0.35, Math.min(1, Math.sqrt(DRAFT_TARGET_MS / fullFrameMs)));
      layout();
    }
  }
  clearTimeout(settleTimer);
  settleTimer = window.setTimeout(settle, 220);
  render();
}

function settle(): void {
  clearTimeout(settleTimer);
  if (!dragging) return;
  dragging = false;
  if (draftScale < 1) {
    draftScale = 1;
    layout();
    renderNow(true); // everything is redrawn at full size, so this is a fair timing
  } else {
    renderNow();
  }
}

function render(): void {
  if (queued) return;
  queued = true;
  requestAnimationFrame(() => {
    queued = false;
    renderNow();
  });
}

/** Size the canvas to fit the stage at the frame's aspect, in device pixels. */
function layout(): void {
  if (!state.fullW) return;
  const f = frame();
  const box = stageEl.getBoundingClientRect();
  const cs = getComputedStyle(stageEl);
  const availW = box.width - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
  const availH = box.height - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom);
  const scale = Math.min(availW / f.w, availH / f.h);
  const cssW = Math.max(1, Math.floor(f.w * scale));
  const cssH = Math.max(1, Math.floor(f.h * scale));
  const dpr = Math.min(window.devicePixelRatio || 1, MAX_DPR);
  const cap = Math.min(1, PREVIEW_MAX_EDGE / (Math.max(cssW, cssH) * dpr)) * draftScale;
  canvas.style.width = cssW + 'px';
  canvas.style.height = cssH + 'px';
  const w = Math.max(1, Math.round(cssW * dpr * cap));
  const h = Math.max(1, Math.round(cssH * dpr * cap));
  if (canvas.width !== w || canvas.height !== h) {
    canvas.width = w;
    canvas.height = h;
  }
}

// ------------------------------------------------------------------ look previews

// Each look button shows the current photo in that look, so nobody has to guess from a name.
const LOOK_W = 176;
const LOOK_H = 108;
const lookThumbs = new Map<string, CanvasRenderingContext2D>();

function renderLookThumbs(): void {
  if (!pipeline.hasSource || exporting || !state.fullW) return;
  const f = frame();
  const aspect = LOOK_W / LOOK_H;
  let w = f.w;
  let h = f.h;
  if (w / h > aspect) w = h * aspect;
  else h = w / aspect;
  const crop = {
    x: (f.x + (f.w - w) / 2) / state.fullW,
    y: (f.y + (f.h - h) / 2) / state.fullH,
    w: w / state.fullW,
    h: h / state.fullH,
  };
  // Borrow the main canvas at thumbnail size. It all happens inside one task, so the
  // screen only ever shows the full preview that is drawn again at the end.
  const mainW = canvas.width;
  const mainH = canvas.height;
  canvas.width = LOOK_W;
  canvas.height = LOOK_H;
  for (const look of LOOKS) {
    pipeline.renderPreview({ look, adjust: DEFAULT_ADJUST, stages: state.stages, showOriginal: false, balance: state.balance }, crop, false);
    lookThumbs.get(look.id)?.drawImage(canvas, 0, 0);
  }
  canvas.width = mainW;
  canvas.height = mainH;
  renderNow();
}

// ------------------------------------------------------------------ photos

const PHOTO_NAME = /\.(jpe?g|png|hei[cf])$/i;
const isPhoto = (f: PhotoFile) => /^image\/(jpeg|png|hei[cf])/i.test(f.type) || PHOTO_NAME.test(f.name ?? '');

/** Thrown when a newer photo was opened while this one was still decoding. */
class Stale extends Error {}

let openToken = 0;
let opening = 0;

const THUMB_PX = 96;
const thumbCanvas = document.createElement('canvas');
thumbCanvas.width = thumbCanvas.height = THUMB_PX;
const thumbCtx = thumbCanvas.getContext('2d', { alpha: false })!;
thumbCtx.imageSmoothingQuality = 'high';

function thumbFrom(src: ImageBitmap): string {
  const s = Math.min(src.width, src.height);
  thumbCtx.drawImage(src, (src.width - s) / 2, (src.height - s) / 2, s, s, 0, 0, THUMB_PX, THUMB_PX);
  return thumbCanvas.toDataURL('image/jpeg', 0.72);
}

/** 'auto' follows the photo's own exposure data. The other two are for tuning and tests. */
let balanceMode: 'auto' | 'dim' | 'off' = 'auto';
const balanceCanvas = document.createElement('canvas');
const balanceCtx = balanceCanvas.getContext('2d', { willReadFrequently: true })!;

/** The lab's colour correction for one photo: none unless it was shot in dim, lamp-coloured light. */
async function balanceFor(file: PhotoFile, picture: ImageBitmap): Promise<Gains> {
  if (balanceMode === 'off') return NO_BALANCE;
  let brightness: number | null = 0;
  if (balanceMode === 'auto') {
    // The EXIF block sits at the front of the file, well inside the first 256 KB.
    brightness = brightnessFromJpeg(new Uint8Array(await file.slice(0, 262144).arrayBuffer()));
  }
  if (brightness === null) return NO_BALANCE;
  const scale = 64 / Math.max(picture.width, picture.height);
  const w = Math.max(1, Math.round(picture.width * scale));
  const h = Math.max(1, Math.round(picture.height * scale));
  balanceCanvas.width = w;
  balanceCanvas.height = h;
  balanceCtx.imageSmoothingQuality = 'high';
  balanceCtx.drawImage(picture, 0, 0, w, h);
  return balanceGains(balanceCtx.getImageData(0, 0, w, h).data, brightness);
}

/**
 * Decode a photo and make it the one on screen. Returns the full-size bitmap,
 * which the caller must close: it is hundreds of megabytes for a 48MP photo.
 */
async function showItem(item: Item): Promise<ImageBitmap> {
  const token = ++openToken;
  const stale = () => token !== openToken || !items.includes(item);
  const decoded = await decodeFile(item.file);
  if (stale()) {
    decoded.bitmap.close();
    throw new Stale();
  }
  const preview = await downscale(decoded.bitmap, PREVIEW_MAX_EDGE);
  if (stale()) {
    if (preview !== decoded.bitmap) preview.close();
    decoded.bitmap.close();
    throw new Stale();
  }
  const balance = await balanceFor(item.file, preview);
  if (stale()) {
    if (preview !== decoded.bitmap) preview.close();
    decoded.bitmap.close();
    throw new Stale();
  }
  state.balance = balance;
  pipeline.setPreviewSource(preview);
  if (!item.thumb) {
    item.thumb = thumbFrom(preview);
    paintThumb(item);
  }
  if (preview !== decoded.bitmap) preview.close();
  current = items.indexOf(item);
  state.file = item.file;
  state.fullW = decoded.width;
  state.fullH = decoded.height;
  app.dataset.empty = 'false';
  syncStrip();
  updateMeta();
  updateExportButtons();
  layout();
  renderNow(true); // a full frame from scratch: this is the timing the draft mode goes by
  return decoded.bitmap;
}

async function openItem(item: Item): Promise<'ok' | 'stale' | 'failed'> {
  opening++;
  setBusy('Opening photo', 0.3);
  try {
    (await showItem(item)).close();
    renderLookThumbs();
    return 'ok';
  } catch (err) {
    if (err instanceof Stale) return 'stale';
    removeItem(item);
    const why = err instanceof Error ? err.message : 'It may be damaged.';
    showError(`Couldn't open ${item.name}. ${why}`);
    return 'failed';
  } finally {
    opening--;
    if (!opening) setBusy(null);
  }
}

async function addFiles(list: Iterable<PhotoFile>, trusted = false): Promise<void> {
  const all = [...list];
  const files = trusted ? all : all.filter(isPhoto);
  if (!all.length || locked) return;
  hideError();
  if (!files.length) {
    showError("Those files aren't photos. Use JPEG, PNG or HEIC.");
    return;
  }
  const had = items.length;
  const added: Item[] = files.map((file) => ({ file, name: file.name || 'photo', thumb: null, thumbFailed: false, done: false, el: null }));
  items.push(...added);
  buildStrip();
  updateExportButtons();
  // Show the first new photo that opens.
  for (const item of added) {
    if (!items.includes(item)) continue;
    if ((await openItem(item)) !== 'failed') break;
  }
  const skipped = all.length - files.length;
  if (skipped) toast(`${skipped} ${skipped === 1 ? 'file was' : 'files were'} skipped. Only JPEG, PNG and HEIC work.`, 4200);
  else if (had && added.length) toast(added.length === 1 ? 'Added 1 photo' : `Added ${added.length} photos`);
  void thumbQueue();
}

function removeItem(item: Item): void {
  const i = items.indexOf(item);
  if (i < 0) return;
  items.splice(i, 1);
  item.el?.remove();
  item.el = null;
  if (!items.length) {
    showLanding();
    return;
  }
  if (i < current) current--;
  else if (i === current) {
    current = -1;
    void openItem(items[Math.min(i, items.length - 1)]);
  }
  buildStrip();
  updateMeta();
  updateExportButtons();
}

function clearAll(): void {
  for (const item of items) item.el?.remove();
  items.length = 0;
  openToken++;
  showLanding();
}

function showLanding(): void {
  current = -1;
  state.file = null;
  state.fullW = 0;
  state.fullH = 0;
  state.balance = NO_BALANCE;
  app.dataset.empty = 'true';
  stripEl.hidden = true;
  hideResult();
  updateMeta();
  updateExportButtons();
}

/** Thumbnails for photos nobody has opened yet, one at a time, whenever nothing bigger is going on. */
let thumbsRunning = false;
const pause = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

async function thumbQueue(): Promise<void> {
  if (thumbsRunning) return;
  thumbsRunning = true;
  try {
    for (;;) {
      const item = items.find((it) => !it.thumb && !it.thumbFailed);
      if (!item) break;
      if (opening || locked) {
        await pause(300);
        continue;
      }
      try {
        const decoded = await decodeFile(item.file);
        if (!item.thumb) item.thumb = thumbFrom(decoded.bitmap);
        decoded.bitmap.close();
      } catch {
        item.thumbFailed = true;
      }
      paintThumb(item);
      await pause(20);
    }
  } finally {
    thumbsRunning = false;
  }
}

// ------------------------------------------------------------------ photo strip

const addBtn = document.createElement('button');
addBtn.type = 'button';
addBtn.className = 'add';
addBtn.id = 'add';
addBtn.textContent = '+ Add photos';

function thumbEl(item: Item): HTMLElement {
  if (item.el) return item.el;
  const wrap = document.createElement('div');
  wrap.className = 'thumb';
  const pick = document.createElement('button');
  pick.type = 'button';
  pick.className = 'thumb-pick';
  pick.title = item.name;
  pick.setAttribute('aria-label', `Show ${item.name}`);
  pick.addEventListener('click', () => {
    if (locked || items[current] === item) return;
    hideError();
    void openItem(item);
  });
  const x = document.createElement('button');
  x.type = 'button';
  x.className = 'thumb-x';
  x.textContent = '✕';
  x.setAttribute('aria-label', `Remove ${item.name}`);
  x.addEventListener('click', () => {
    if (!locked) removeItem(item);
  });
  wrap.append(pick, x);
  item.el = wrap;
  paintThumb(item);
  return wrap;
}

function paintThumb(item: Item): void {
  const pick = item.el?.firstElementChild;
  if (!pick) return;
  if (item.thumb) {
    const img = new Image();
    img.src = item.thumb;
    img.alt = '';
    img.draggable = false;
    pick.replaceChildren(img);
  } else {
    pick.textContent = item.thumbFailed ? '?' : String(items.indexOf(item) + 1);
  }
}

function buildStrip(): void {
  stripEl.hidden = items.length === 0;
  stripEl.replaceChildren(...items.map(thumbEl), addBtn);
  for (const item of items) if (!item.thumb) paintThumb(item); // the numbers shift when one is removed
  syncStrip();
}

function syncStrip(): void {
  items.forEach((item, i) => {
    item.el?.setAttribute('aria-current', String(i === current));
    item.el?.classList.toggle('done', item.done);
  });
  const el = items[current]?.el;
  if (el) {
    // Keep the current photo in view without moving anything but the strip itself.
    const left = el.offsetLeft - stripEl.offsetLeft;
    if (left < stripEl.scrollLeft + 8) stripEl.scrollLeft = left - 14;
    else if (left + el.offsetWidth > stripEl.scrollLeft + stripEl.clientWidth - 8) {
      stripEl.scrollLeft = left + el.offsetWidth - stripEl.clientWidth + 14;
    }
  }
}

/** Any change to the look or sliders means earlier exports no longer match what is on screen. */
function settingsChanged(): void {
  let any = false;
  for (const item of items) {
    if (item.done) any = true;
    item.done = false;
  }
  if (any) syncStrip();
}

function updateMeta(): void {
  if (current < 0 || !state.fullW) {
    meta.textContent = '';
    return;
  }
  const f = frame();
  const mp = (f.w * f.h) / 1e6;
  const where = items.length > 1 ? `${current + 1} of ${items.length} · ` : '';
  meta.textContent = `${where}${f.w} × ${f.h} · ${mp >= 10 ? mp.toFixed(0) : mp.toFixed(1)} MP`;
  meta.title = items[current]?.name ?? '';
}

// ------------------------------------------------------------------ export

async function runExport(opts: ExportOptions & { maxEdge?: number; full?: ImageBitmap } = {}): Promise<ExportResult> {
  if (!state.file) throw new Error('No photo loaded.');
  // Freeze the settings now, so moving a slider mid-export can't change later tiles.
  const frozen: RenderSettings = {
    look: state.look,
    adjust: { ...state.adjust },
    stages: { ...state.stages },
    showOriginal: false,
    balance: state.balance,
  };
  const crop32 = state.crop32;
  let full = opts.full ?? (await decodeFile(state.file)).bitmap;
  if (opts.maxEdge) {
    const small = await downscale(full, opts.maxEdge);
    if (small !== full) full.close();
    full = small;
  }
  exporting = true;
  try {
    const rect = cropRect(full.width, full.height, crop32);
    return await exportJpeg(pipeline, full, rect, frozen, opts);
  } finally {
    exporting = false;
    full.close();
    renderNow(); // export reused the render targets; put the preview back
  }
}

let locked = false; // an export is running: the settings and the photo list hold still
let stopRequested = false;

function setLock(on: boolean): void {
  locked = on;
  app.dataset.lock = String(on);
}

function outputName(item: Item, used: Set<string>): string {
  const base = item.name.replace(/\.[^.]+$/, '') || 'photo';
  let name = `${base}-${state.look.id}.jpg`;
  for (let n = 2; used.has(name.toLowerCase()); n++) name = `${base}-${state.look.id}-${n}.jpg`;
  used.add(name.toLowerCase());
  return name;
}

/** Export these photos one after another with the settings as they are now, then hand them over. */
async function exportItems(list: Item[]): Promise<File[]> {
  if (!list.length || locked || opening) return [];
  hideError();
  hideResult();
  setLock(true);
  stopRequested = false;
  cancelBtn.hidden = list.length < 2;
  const back = items[current];
  const used = new Set<string>();
  const files: File[] = [];
  let failed = 0;
  const label = (n: number) => (list.length > 1 ? `Exporting ${n} of ${list.length}` : 'Exporting full resolution');
  // A long batch shouldn't be cut short by the screen going to sleep.
  const wake = await navigator.wakeLock?.request('screen').catch(() => null);
  try {
    for (let n = 0; n < list.length && !stopRequested; n++) {
      const item = list[n];
      const at = (p: number) => setBusy(label(n + 1), (n + p) / list.length);
      at(0);
      try {
        // The photo being exported is put on screen first: the halation map comes from the
        // preview, and it lets people watch the batch go by.
        const full = list.length === 1 && item === back ? undefined : await showItem(item);
        const result = await runExport({
          full,
          onProgress: (p) => {
            if (stopRequested) throw new DOMException('Stopped', 'AbortError');
            at(p);
          },
        });
        files.push(new File([result.blob], outputName(item, used), { type: 'image/jpeg' }));
        item.done = true;
        syncStrip();
      } catch (err) {
        if (err instanceof DOMException && err.name === 'AbortError') break;
        console.error(err);
        failed++;
      }
    }
    if (back && items[current] !== back && items.includes(back)) {
      try {
        (await showItem(back)).close();
      } catch {
        /* the batch result still stands */
      }
    }
  } finally {
    void wake?.release();
    cancelBtn.hidden = true;
    setBusy(null);
    setLock(false);
    renderNow();
  }
  if (failed) showError(`${failed} of ${list.length} ${list.length === 1 ? 'photo' : 'photos'} couldn't be exported.`);
  else if (!files.length && stopRequested) toast('Export stopped');
  return files;
}

// ------------------------------------------------------------------ saving

const canShare = (files: File[]) => {
  // On phones the share sheet is the way into the photo library.
  if (!matchMedia('(pointer: coarse)').matches) return false;
  try {
    return !!navigator.canShare?.({ files });
  } catch {
    return false;
  }
};

async function share(files: File[]): Promise<'shared' | 'dismissed' | 'blocked' | 'failed'> {
  try {
    await navigator.share({ files });
    return 'shared';
  } catch (err) {
    const name = err instanceof DOMException ? err.name : '';
    // A long export uses up the tap that started it, and browsers then refuse to open the
    // share sheet. 'blocked' means: ask for a fresh tap.
    return name === 'AbortError' ? 'dismissed' : name === 'NotAllowedError' ? 'blocked' : 'failed';
  }
}

function saveAs(blob: Blob, name: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
}

async function download(files: File[]): Promise<void> {
  if (files.length === 1) {
    saveAs(files[0], files[0].name);
    toast(`Saved ${files[0].name}`);
    return;
  }
  const entries = files.map((f) => ({ name: f.name, blob: f }));
  if (!fitsInZip(entries)) {
    for (const f of files) {
      saveAs(f, f.name);
      await pause(350);
    }
    return;
  }
  setBusy('Packing the photos into one file', 0);
  try {
    const zip = await zipStore(entries, (p) => setBusy('Packing the photos into one file', p));
    saveAs(zip, `negative-${files.length}-photos.zip`);
    toast(`Saved ${files.length} photos as one ZIP file`);
  } finally {
    setBusy(null);
  }
}

let ready: File[] = [];

function showResult(files: File[]): void {
  ready = files;
  $('result-text').textContent = files.length === 1 ? 'Your photo is ready' : `${files.length} photos are ready`;
  resultEl.hidden = false;
  updateDock();
}

function hideResult(): void {
  ready = [];
  resultEl.hidden = true;
  updateDock();
}

async function deliver(files: File[]): Promise<void> {
  if (!files.length) return;
  if (!canShare(files)) {
    await download(files);
    return;
  }
  if (files.length === 1) {
    const r = await share(files);
    if (r === 'shared') return;
    if (r === 'failed') {
      await download(files);
      return;
    }
  }
  showResult(files); // a fresh tap on Save opens the share sheet
}

$('result-save').addEventListener('click', async () => {
  const files = ready;
  if (!files.length) return;
  const r = await share(files);
  if (r === 'dismissed') return; // they closed the sheet; keep the offer open
  if (r !== 'shared') await download(files);
  hideResult();
});
$('result-close').addEventListener('click', hideResult);
cancelBtn.addEventListener('click', () => {
  stopRequested = true;
  busyText.textContent = 'Stopping';
});

function updateExportButtons(): void {
  const n = items.length;
  exportBtn.disabled = n === 0 || current < 0;
  exportBtn.textContent = n > 1 ? `Export all ${n}` : 'Export JPEG';
  exportOneBtn.hidden = n < 2;
}

exportBtn.addEventListener('click', async () => {
  if (current < 0) return;
  await deliver(await exportItems(items.length > 1 ? [...items] : [items[current]]));
});
exportOneBtn.addEventListener('click', async () => {
  if (current < 0) return;
  await deliver(await exportItems([items[current]]));
});

// ------------------------------------------------------------------ controls

interface SliderDef {
  key: keyof Adjust;
  label: string;
  min: number;
  max: number;
  step: number;
  /** slider position -> adjust value */
  to: (v: number) => number;
  from: (v: number) => number;
  format: (v: number) => string;
}

const signed = (v: number, digits = 0) => (v > 0 ? '+' : v < 0 ? '−' : '') + Math.abs(v).toFixed(digits);

const SLIDERS: SliderDef[] = [
  { key: 'strength', label: 'Strength', min: 0, max: 100, step: 1, to: (v) => v / 100, from: (v) => v * 100, format: (v) => `${v}` },
  { key: 'exposure', label: 'Exposure', min: -150, max: 150, step: 5, to: (v) => v / 100, from: (v) => v * 100, format: (v) => signed(v / 100, 2) },
  { key: 'warmth', label: 'Warmth', min: -100, max: 100, step: 1, to: (v) => v / 100, from: (v) => v * 100, format: (v) => signed(v) },
  { key: 'shadows', label: 'Shadows', min: -100, max: 100, step: 1, to: (v) => v / 100, from: (v) => v * 100, format: (v) => (v === 0 ? 'film' : `${v > 0 ? 'cool' : 'warm'} ${Math.abs(v)}`) },
  { key: 'grain', label: 'Grain', min: 0, max: 200, step: 1, to: (v) => v / 100, from: (v) => v * 100, format: (v) => `${v}` },
  { key: 'halation', label: 'Halation', min: 0, max: 200, step: 1, to: (v) => v / 100, from: (v) => v * 100, format: (v) => `${v}` },
];

interface SliderUi {
  def: SliderDef;
  row: HTMLElement;
  input: HTMLInputElement;
  out: HTMLOutputElement;
  tool: HTMLButtonElement;
  toolVal: HTMLElement;
}

const sliderInputs = new Map<keyof Adjust, SliderUi>();

// On a phone one slider shows at a time, picked from a row of six. That keeps the photo big.
// Wide screens have room for all six and hide the picker.
function buildSliders(): void {
  const host = $('sliders');
  const tools = $('tools');
  for (const def of SLIDERS) {
    const id = `s-${def.key}`;

    const tool = document.createElement('button');
    tool.type = 'button';
    tool.className = 'tool';
    tool.setAttribute('role', 'tab');
    tool.setAttribute('aria-controls', `row-${def.key}`);
    const toolVal = document.createElement('span');
    toolVal.className = 'tool-val';
    const toolName = document.createElement('span');
    toolName.className = 'tool-name';
    toolName.textContent = def.label;
    tool.append(toolVal, toolName);
    tool.addEventListener('click', () => setTool(def.key));
    tool.addEventListener('dblclick', () => resetSlider(def.key));
    tools.append(tool);

    const row = document.createElement('div');
    row.className = 'slider';
    row.id = `row-${def.key}`;
    const label = document.createElement('label');
    label.htmlFor = id;
    label.textContent = def.label;
    const input = document.createElement('input');
    input.type = 'range';
    input.id = id;
    input.min = String(def.min);
    input.max = String(def.max);
    input.step = String(def.step);
    input.setAttribute('aria-label', def.label);
    const out = document.createElement('output');
    out.htmlFor.add(id);
    const reset = document.createElement('button');
    reset.type = 'button';
    reset.className = 'reset';
    reset.textContent = '↺';
    reset.title = `Reset ${def.label}`;
    reset.setAttribute('aria-label', `Reset ${def.label}`);
    reset.addEventListener('click', () => resetSlider(def.key));
    row.append(label, input, out, reset);
    host.append(row);

    sliderInputs.set(def.key, { def, row, input, out, tool, toolVal });
    input.addEventListener('input', () => {
      state.adjust[def.key] = def.to(Number(input.value));
      syncSlider(def.key);
      settingsChanged();
      renderInteractive();
    });
    input.addEventListener('change', settle);
    // Double-tap the label to put one slider back.
    label.addEventListener('dblclick', () => resetSlider(def.key));
    syncSlider(def.key);
  }
  setTool('strength');
}

function setTool(key: keyof Adjust): void {
  for (const [k, s] of sliderInputs) {
    s.row.classList.toggle('active', k === key);
    s.tool.setAttribute('aria-selected', String(k === key));
  }
}

function resetSlider(key: keyof Adjust): void {
  state.adjust[key] = DEFAULT_ADJUST[key];
  syncSlider(key);
  settingsChanged();
  render();
}

function syncSlider(key: keyof Adjust): void {
  const s = sliderInputs.get(key)!;
  const v = Math.round(s.def.from(state.adjust[key]));
  const text = s.def.format(v);
  const changed = Math.abs(state.adjust[key] - DEFAULT_ADJUST[key]) > 1e-6;
  s.input.value = String(v);
  s.out.textContent = text;
  s.toolVal.textContent = text;
  s.row.classList.toggle('changed', changed);
  s.tool.classList.toggle('changed', changed);
  s.input.style.setProperty('--fill', `${((v - s.def.min) / (s.def.max - s.def.min)) * 100}%`);
}

function buildLooks(): void {
  const host = $('looks');
  const help = $('help-looks');
  for (const look of LOOKS) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'look';
    b.setAttribute('role', 'radio');
    b.dataset.id = look.id;
    b.title = look.blurb;
    const c = document.createElement('canvas');
    c.width = LOOK_W;
    c.height = LOOK_H;
    lookThumbs.set(look.id, c.getContext('2d', { alpha: false })!);
    const name = document.createElement('span');
    name.textContent = look.name;
    b.append(c, name);
    b.addEventListener('click', () => setLook(look.id));
    host.append(b);

    const dt = document.createElement('dt');
    dt.textContent = look.name;
    const dd = document.createElement('dd');
    dd.textContent = look.blurb;
    help.append(dt, dd);
  }
  syncLooks();
}

function setLook(id: string): void {
  state.look = lookById(id);
  syncLooks();
  settingsChanged();
  render();
}

function syncLooks(): void {
  for (const b of $('looks').querySelectorAll<HTMLButtonElement>('.look')) {
    b.setAttribute('aria-checked', String(b.dataset.id === state.look.id));
  }
  blurbEl.textContent = state.look.blurb;
}

cropInput.addEventListener('change', () => {
  state.crop32 = cropInput.checked;
  if (!state.fullW) return;
  settingsChanged();
  updateMeta();
  layout();
  renderNow();
  renderLookThumbs();
});

// Press and hold, on the photo or on the button beside it, to compare with the original.
let holdTimer = 0;
function startHold(): void {
  if (!pipeline.hasSource || state.hold) return;
  state.hold = true;
  badge.classList.add('on');
  renderNow();
}
function endHold(): void {
  clearTimeout(holdTimer);
  if (!state.hold) return;
  state.hold = false;
  badge.classList.remove('on');
  renderNow();
}
canvas.addEventListener('pointerdown', (e) => {
  if (!pipeline.hasSource) return;
  canvas.setPointerCapture(e.pointerId);
  clearTimeout(holdTimer);
  holdTimer = window.setTimeout(startHold, HOLD_DELAY_MS);
});
canvas.addEventListener('pointerup', endHold);
canvas.addEventListener('pointercancel', endHold);
canvas.addEventListener('contextmenu', (e) => e.preventDefault());

const compareBtn = $('compare');
compareBtn.addEventListener('pointerdown', (e) => {
  compareBtn.setPointerCapture(e.pointerId);
  startHold();
});
compareBtn.addEventListener('pointerup', endHold);
compareBtn.addEventListener('pointercancel', endHold);
compareBtn.addEventListener('contextmenu', (e) => e.preventDefault());
compareBtn.addEventListener('keydown', (e) => {
  if ((e.key === ' ' || e.key === 'Enter') && !e.repeat) startHold();
});
compareBtn.addEventListener('keyup', endHold);
compareBtn.addEventListener('blur', endHold);

// Adding photos: buttons, drag and drop, paste.
const pick = () => fileInput.click();
addBtn.addEventListener('click', pick);
$('choose').addEventListener('click', pick);
fileInput.addEventListener('change', () => {
  const files = [...(fileInput.files ?? [])];
  fileInput.value = '';
  void addFiles(files);
});

const sampleBtn = $<HTMLButtonElement>('try-sample');
sampleBtn.addEventListener('click', async () => {
  if (sampleBtn.disabled) return;
  sampleBtn.disabled = true;
  setBusy('Loading the sample', 0.2);
  try {
    const res = await fetch('/demo/before.jpg');
    if (!res.ok) throw new Error(String(res.status));
    await addFiles([new File([await res.blob()], 'sample.jpg', { type: 'image/jpeg' })]);
  } catch {
    setBusy(null);
    showError("The sample photo didn't load. Check your connection, or choose a photo of your own.");
  } finally {
    sampleBtn.disabled = false;
  }
});

const hasFiles = (e: DragEvent) => [...(e.dataTransfer?.types ?? [])].includes('Files');
window.addEventListener('dragover', (e) => {
  if (!hasFiles(e)) return;
  e.preventDefault();
  stageEl.classList.add('drag');
});
window.addEventListener('dragleave', (e) => {
  if (!e.relatedTarget) stageEl.classList.remove('drag');
});
window.addEventListener('drop', (e) => {
  if (!hasFiles(e)) return;
  e.preventDefault();
  stageEl.classList.remove('drag');
  void addFiles([...(e.dataTransfer?.files ?? [])]);
});
window.addEventListener('paste', (e) => {
  const files = [...(e.clipboardData?.files ?? [])];
  if (files.length) void addFiles(files);
});

// Left and right arrows walk through the batch on a keyboard.
window.addEventListener('keydown', (e) => {
  if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
  if (e.target instanceof HTMLInputElement || sheet.open || locked || items.length < 2 || current < 0) return;
  const next = items[current + (e.key === 'ArrowRight' ? 1 : -1)];
  if (next) void openItem(next);
});

new ResizeObserver(() => {
  layout();
  renderNow();
}).observe(stageEl);

// ------------------------------------------------------------------ landing and help

// The before/after on the landing screen. A plain range input does the dragging, so it
// works with a finger, a mouse and the keyboard alike.
const demo = $('demo');
const demoRange = demo.querySelector<HTMLInputElement>('.demo-range')!;
const setSplit = (v: number) => demo.style.setProperty('--split', `${v}%`);
let introFrame = 0;
const stopIntro = () => {
  cancelAnimationFrame(introFrame);
  introFrame = -1;
};
demoRange.addEventListener('input', () => {
  stopIntro();
  setSplit(Number(demoRange.value));
});
demoRange.addEventListener('pointerdown', stopIntro);

// One slow sweep on arrival shows that the picture is two pictures.
if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
  const stops: [number, number][] = [
    [0, 50],
    [0.34, 84],
    [0.76, 22],
    [1, 50],
  ];
  const ease = (t: number) => (t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) ** 2 / 2);
  const began = performance.now() + 900;
  const tick = (now: number) => {
    if (introFrame < 0) return;
    const t = Math.min(1, Math.max(0, (now - began) / 2800));
    let i = 1;
    while (i < stops.length - 1 && t > stops[i][0]) i++;
    const [t0, v0] = stops[i - 1];
    const [t1, v1] = stops[i];
    const v = v0 + (v1 - v0) * ease((t - t0) / (t1 - t0));
    setSplit(v);
    demoRange.value = String(Math.round(v));
    if (t < 1 && app.dataset.empty === 'true') introFrame = requestAnimationFrame(tick);
  };
  introFrame = requestAnimationFrame(tick);
}

const sheet = $<HTMLDialogElement>('sheet');
$('help').addEventListener('click', () => sheet.showModal());
$('sheet-close').addEventListener('click', () => sheet.close());
sheet.addEventListener('click', (e) => {
  if (e.target === sheet) sheet.close(); // a tap on the backdrop
});

// ------------------------------------------------------------------ status

function updateDock(): void {
  stageEl.dataset.dock = String(!busy.hidden || !resultEl.hidden || !toastEl.hidden || !errorEl.hidden);
}

function setBusy(text: string | null, fraction = 0): void {
  busy.hidden = text === null;
  if (text !== null) {
    busyText.textContent = text;
    progress.style.width = `${Math.round(fraction * 100)}%`;
  }
  updateDock();
}

let toastTimer = 0;
function toast(msg: string, ms = 2800): void {
  toastEl.textContent = msg;
  toastEl.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => {
    toastEl.hidden = true;
    updateDock();
  }, ms);
  updateDock();
}

function showError(msg: string): void {
  errorEl.textContent = msg;
  errorEl.hidden = false;
  updateDock();
}

function hideError(): void {
  errorEl.hidden = true;
  updateDock();
}

errorEl.addEventListener('click', hideError);

// ------------------------------------------------------------------ debug

const debugOn = params.has('debug');
const debugEl = $('debug');
let readout: HTMLSpanElement | null = null;

function buildDebug(): void {
  if (!debugOn) return;
  debugEl.hidden = false;
  for (const key of Object.keys(state.stages) as (keyof Stages)[]) {
    const label = document.createElement('label');
    const box = document.createElement('input');
    box.type = 'checkbox';
    box.checked = state.stages[key];
    box.addEventListener('change', () => {
      state.stages[key] = box.checked;
      render();
    });
    label.append(box, key);
    debugEl.append(label);
  }
  readout = document.createElement('span');
  debugEl.append(readout);
}

function updateDebugReadout(): void {
  if (readout) {
    readout.textContent = `${canvas.width}×${canvas.height} · ${lastRenderMs.toFixed(1)} ms (full frame ${fullFrameMs.toFixed(0)} ms) · ${
      pipeline.floatTargets ? 'float16' : '8-bit fallback'
    } · maxTex ${pipeline.maxTextureSize}`;
  }
}

buildLooks();
buildSliders();
buildDebug();
updateExportButtons();

// ------------------------------------------------------------------ test hook

/** Used by scripts/tune.cjs and the checks. Not part of the UI. */
const hook = {
  state,
  looks: ALL_LOOKS,
  pipeline,
  items,
  /** Replace whatever is open with this one photo. */
  async load(file: PhotoFile) {
    clearAll();
    await addFiles([file], true);
  },
  clear: clearAll,
  render: renderNow,
  setLook,
  setAdjust(a: Partial<Adjust>) {
    Object.assign(state.adjust, a);
    for (const k of sliderInputs.keys()) syncSlider(k);
    renderNow();
  },
  setStages(s: Partial<Stages>) {
    Object.assign(state.stages, s);
    renderNow();
  },
  setCrop(on: boolean) {
    cropInput.checked = on;
    cropInput.dispatchEvent(new Event('change'));
  },
  /** Replace constants of the current look without a rebuild. */
  patchLook(patch: Partial<Look>) {
    state.look = { ...state.look, ...patch };
    renderNow();
  },
  /**
   * How the colour correction decides. 'auto' reads the photo's exposure data, 'dim' treats
   * every photo as shot in a dim room, 'off' never corrects. Takes effect on the next photo opened.
   */
  setBalance(mode: 'auto' | 'dim' | 'off') {
    balanceMode = mode;
  },
  export: runExport,
  /** Export every photo and return the files, without the share sheet or a download. */
  exportAll: () => exportItems([...items]),
  get current() {
    return current;
  },
  get lastRenderMs() {
    return lastRenderMs;
  },
  get fullFrameMs() {
    return fullFrameMs;
  },
};
declare global {
  interface Window {
    __film: typeof hook;
  }
}
window.__film = hook;
