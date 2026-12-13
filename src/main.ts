import { decodeFile, downscale } from './film/decode';
import { cropRect, exportJpeg, type ExportOptions, type ExportResult } from './film/export';
import { LOOKS, lookById, type Look } from './film/looks';
import { ALL_STAGES, DEFAULT_ADJUST, FilmPipeline, type Adjust, type RenderSettings, type Stages } from './film/pipeline';

const PREVIEW_MAX_EDGE = 2048;
const MAX_DPR = 3;
const HOLD_DELAY_MS = 140;

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const app = $('app');
const stageEl = $('stage');
const canvas = $<HTMLCanvasElement>('view');
const fileInput = $<HTMLInputElement>('file');
const exportBtn = $<HTMLButtonElement>('export');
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
}

const state: State = {
  look: lookById(params.get('look') ?? LOOKS[0].id),
  adjust: { ...DEFAULT_ADJUST },
  stages: { ...ALL_STAGES },
  crop32: false,
  hold: false,
  file: null,
  fullW: 0,
  fullH: 0,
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
  return { look: state.look, adjust: state.adjust, stages: state.stages, showOriginal: state.hold };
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

// ------------------------------------------------------------------ loading

async function load(file: Blob & { name?: string }): Promise<void> {
  hideError();
  setBusy('Opening photo', 0.3);
  try {
    const decoded = await decodeFile(file);
    const preview = await downscale(decoded.bitmap, PREVIEW_MAX_EDGE);
    pipeline.setPreviewSource(preview);
    // The full-size bitmap is hundreds of megabytes for a 48MP photo. Drop it
    // now and decode again at export time.
    if (preview !== decoded.bitmap) decoded.bitmap.close();
    preview.close();
    state.file = file;
    state.fullW = decoded.width;
    state.fullH = decoded.height;
    app.dataset.empty = 'false';
    exportBtn.disabled = false;
    updateMeta();
    layout();
    renderNow(true); // a full frame from scratch: this is the timing the draft mode goes by
  } catch (err) {
    showError(err instanceof Error ? err.message : 'Could not open that photo.');
  } finally {
    setBusy(null);
  }
}

function updateMeta(): void {
  const f = frame();
  const mp = (f.w * f.h) / 1e6;
  meta.textContent = `${f.w} × ${f.h} · ${mp >= 10 ? mp.toFixed(0) : mp.toFixed(1)} MP`;
}

// ------------------------------------------------------------------ export

async function runExport(opts: ExportOptions & { maxEdge?: number } = {}): Promise<ExportResult> {
  if (!state.file) throw new Error('No photo loaded.');
  // Freeze the settings now, so moving a slider mid-export can't change later tiles.
  const frozen: RenderSettings = { look: state.look, adjust: { ...state.adjust }, stages: { ...state.stages }, showOriginal: false };
  const crop32 = state.crop32;
  const decoded = await decodeFile(state.file);
  let full = decoded.bitmap;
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

async function save(blob: Blob): Promise<void> {
  const base = (state.file?.name ?? 'photo').replace(/\.[^.]+$/, '');
  const name = `${base}-${state.look.id}.jpg`;
  const file = new File([blob], name, { type: 'image/jpeg' });
  // On phones the share sheet is the way into the photo library.
  const touch = matchMedia('(pointer: coarse)').matches;
  if (touch && navigator.canShare?.({ files: [file] })) {
    try {
      await navigator.share({ files: [file] });
      return;
    } catch (err) {
      if (err instanceof DOMException && err.name === 'AbortError') return; // user closed the sheet
    }
  }
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
}

exportBtn.addEventListener('click', async () => {
  if (!state.file || exportBtn.disabled) return;
  hideError();
  exportBtn.disabled = true;
  setBusy('Exporting full resolution', 0);
  try {
    const result = await runExport({ onProgress: (p) => setBusy('Exporting full resolution', p) });
    await save(result.blob);
  } catch (err) {
    showError(err instanceof Error ? `Export failed. ${err.message}` : 'Export failed.');
  } finally {
    setBusy(null);
    exportBtn.disabled = false;
  }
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

const sliderInputs = new Map<keyof Adjust, { input: HTMLInputElement; out: HTMLOutputElement; def: SliderDef }>();

function buildSliders(): void {
  const host = $('sliders');
  for (const def of SLIDERS) {
    const row = document.createElement('div');
    row.className = 'slider';
    const id = `s-${def.key}`;
    const label = document.createElement('label');
    label.htmlFor = id;
    label.textContent = def.label;
    const input = document.createElement('input');
    input.type = 'range';
    input.id = id;
    input.min = String(def.min);
    input.max = String(def.max);
    input.step = String(def.step);
    const out = document.createElement('output');
    out.htmlFor.add(id);
    row.append(label, input, out);
    host.append(row);
    sliderInputs.set(def.key, { input, out, def });
    input.addEventListener('input', () => {
      state.adjust[def.key] = def.to(Number(input.value));
      syncSlider(def.key);
      renderInteractive();
    });
    input.addEventListener('change', settle);
    // Double-tap the label to put one slider back.
    label.addEventListener('dblclick', () => {
      state.adjust[def.key] = DEFAULT_ADJUST[def.key];
      syncSlider(def.key);
      render();
    });
    syncSlider(def.key);
  }
}

function syncSlider(key: keyof Adjust): void {
  const s = sliderInputs.get(key)!;
  const v = Math.round(s.def.from(state.adjust[key]));
  s.input.value = String(v);
  s.out.textContent = s.def.format(v);
  s.input.style.setProperty('--fill', `${((v - s.def.min) / (s.def.max - s.def.min)) * 100}%`);
}

function buildLooks(): void {
  const host = $('looks');
  for (const look of LOOKS) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'look';
    b.setAttribute('role', 'radio');
    b.dataset.id = look.id;
    b.textContent = look.name;
    b.title = look.blurb;
    b.addEventListener('click', () => setLook(look.id));
    host.append(b);
  }
  syncLooks();
}

function setLook(id: string): void {
  state.look = lookById(id);
  syncLooks();
  render();
}

function syncLooks(): void {
  for (const b of $('looks').querySelectorAll<HTMLButtonElement>('.look')) {
    b.setAttribute('aria-checked', String(b.dataset.id === state.look.id));
  }
}

cropInput.addEventListener('change', () => {
  state.crop32 = cropInput.checked;
  if (!state.fullW) return;
  updateMeta();
  layout();
  renderNow();
});

// Press and hold to compare with the original.
let holdTimer = 0;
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
  holdTimer = window.setTimeout(() => {
    state.hold = true;
    badge.classList.add('on');
    renderNow();
  }, HOLD_DELAY_MS);
});
canvas.addEventListener('pointerup', endHold);
canvas.addEventListener('pointercancel', endHold);
canvas.addEventListener('contextmenu', (e) => e.preventDefault());

// Open: button, empty state, drag and drop, paste.
const pick = () => fileInput.click();
$('open').addEventListener('click', pick);
$('empty').addEventListener('click', pick);
fileInput.addEventListener('change', () => {
  const f = fileInput.files?.[0];
  if (f) void load(f);
  fileInput.value = '';
});
window.addEventListener('dragover', (e) => {
  e.preventDefault();
  stageEl.classList.add('drag');
});
window.addEventListener('dragleave', () => stageEl.classList.remove('drag'));
window.addEventListener('drop', (e) => {
  e.preventDefault();
  stageEl.classList.remove('drag');
  const f = e.dataTransfer?.files?.[0];
  if (f) void load(f);
});
window.addEventListener('paste', (e) => {
  const f = e.clipboardData?.files?.[0];
  if (f) void load(f);
});

new ResizeObserver(() => {
  layout();
  renderNow();
}).observe(stageEl);

// ------------------------------------------------------------------ status

function setBusy(text: string | null, fraction = 0): void {
  busy.hidden = text === null;
  if (text !== null) {
    busyText.textContent = text;
    progress.style.width = `${Math.round(fraction * 100)}%`;
  }
}

function showError(msg: string): void {
  errorEl.textContent = msg;
  errorEl.hidden = false;
}

function hideError(): void {
  errorEl.hidden = true;
}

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

// ------------------------------------------------------------------ test hook

/** Used by scripts/tune.cjs and the checks. Not part of the UI. */
const hook = {
  state,
  looks: LOOKS,
  pipeline,
  load,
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
  export: runExport,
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
