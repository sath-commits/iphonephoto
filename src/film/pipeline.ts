import { BAND_CENTERS, type Look } from './looks';
import { BLUR, DEVELOP, FINAL, INGEST, VERT } from './shaders';

/** Which pipeline stages run. Stage 1 (decode/linearize) and 7 (encode) always run. */
export interface Stages {
  soften: boolean; // 2
  tone: boolean; // 3
  color: boolean; // 4
  halation: boolean; // 5
  grain: boolean; // 6
}

export const ALL_STAGES: Stages = { soften: true, tone: true, color: true, halation: true, grain: true };

type Vec3 = [number, number, number];

/** User-facing controls. All are relative to the look's defaults. */
export interface Adjust {
  strength: number; // 0..1
  exposure: number; // stops
  warmth: number; // -1..1
  grain: number; // multiplier, 1 = look default
  halation: number; // multiplier, 1 = look default
  shadows: number; // -1 warmer .. 0 as the scans .. +1 cool green-cyan
}

export const DEFAULT_ADJUST: Adjust = { strength: 1, exposure: 0, warmth: 0, grain: 1, halation: 1, shadows: 0 };

export interface RenderSettings {
  look: Look;
  adjust: Adjust;
  stages: Stages;
  showOriginal: boolean;
  /** The lab's colour correction for this photo (see balance.ts). Leave out for none. */
  balance?: Vec3;
}

/** A rectangle in normalized source coordinates (0..1, origin top-left). */
export interface UvRect {
  x: number;
  y: number;
  w: number;
  h: number;
}

interface Target {
  fbo: WebGLFramebuffer;
  tex: WebGLTexture;
  w: number;
  h: number;
}

interface Program {
  prog: WebGLProgram;
  uniforms: Map<string, WebGLUniformLocation | null>;
}

const HAL_LONG_EDGE = 384;
/** Width of the ramp above a look's halation threshold. The shaders use the same number. */
const HAL_KNEE = 0.14;
/** Long edge of the bloom map. Finer than the halation map, since the bloom is a narrow blur. */
const BLOOM_LONG_EDGE = 768;

export class FilmPipeline {
  readonly gl: WebGL2RenderingContext;
  readonly floatTargets: boolean;
  readonly maxTextureSize: number;

  private programs: Record<'ingest' | 'blur' | 'develop' | 'final', Program>;
  private targets = new Map<string, Target>();
  private previewTex: WebGLTexture | null = null;
  private tileTex: WebGLTexture | null = null;

  // The preview keeps the result of each stage group and redoes only what a change touches:
  // Strength, Grain and Halation redraw the last pass alone; Exposure, Warmth and Shadows
  // redo tone and colour but reuse the softened source.
  private sourceId = 0;
  private softKey = '';
  private devKey = '';
  private halKey = '';

  /** When set, every pass is timed (forces the GPU to finish each one). Read `passTimes` after a render. */
  profile = false;
  passTimes: { pass: string; ms: number }[] = [];
  private passStart = 0;

  constructor(readonly canvas: HTMLCanvasElement) {
    const gl = canvas.getContext('webgl2', {
      antialias: false,
      alpha: false,
      depth: false,
      stencil: false,
      premultipliedAlpha: false,
      preserveDrawingBuffer: false,
      powerPreference: 'high-performance',
    });
    if (!gl) throw new Error('WebGL2 is not available in this browser.');
    this.gl = gl;

    // Rendering to RGBA16F needs one of these. Linear filtering of 16F is core in WebGL2.
    this.floatTargets = !!(gl.getExtension('EXT_color_buffer_float') || gl.getExtension('EXT_color_buffer_half_float'));
    this.maxTextureSize = gl.getParameter(gl.MAX_TEXTURE_SIZE) as number;

    const f = this.floatTargets;
    this.programs = {
      ingest: this.compile(INGEST(f)),
      blur: this.compile(BLUR(f)),
      develop: this.compile(DEVELOP(f)),
      final: this.compile(FINAL(f)),
    };

    // One oversized triangle covers the viewport.
    const vao = gl.createVertexArray();
    gl.bindVertexArray(vao);
    const buf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);

    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.pixelStorei(gl.PACK_ALIGNMENT, 1);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.BLEND);
  }

  // ---------------------------------------------------------------- sources

  /** Screen-resolution copy of the photo. Drives the preview and the halation map. */
  setPreviewSource(image: TexImageSource): void {
    const gl = this.gl;
    if (this.previewTex) gl.deleteTexture(this.previewTex);
    this.previewTex = this.uploadSrgb(image, true);
    this.sourceId++;
  }

  /**
   * Entry point for a future RAW/DNG decoder: scene-linear float RGBA, row 0 at the top.
   * The rest of the pipeline does not care which of the two source kinds it gets.
   */
  setPreviewSourceLinear(data: Float32Array, width: number, height: number): void {
    const gl = this.gl;
    if (this.previewTex) gl.deleteTexture(this.previewTex);
    this.previewTex = this.uploadLinear(data, width, height);
    this.sourceId++;
  }

  get hasSource(): boolean {
    return this.previewTex !== null;
  }

  private uploadSrgb(image: TexImageSource, mipmaps: boolean): WebGLTexture {
    const gl = this.gl;
    const tex = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, tex);
    // SRGB8_ALPHA8 makes the GPU convert to linear on every sample, including
    // inside bilinear filtering, so nothing downstream ever sees encoded values.
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.SRGB8_ALPHA8, gl.RGBA, gl.UNSIGNED_BYTE, image);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    if (mipmaps) {
      gl.generateMipmap(gl.TEXTURE_2D);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
    } else {
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    }
    return tex;
  }

  private uploadLinear(data: Float32Array, width: number, height: number): WebGLTexture {
    const gl = this.gl;
    const tex = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, width, height, 0, gl.RGBA, gl.FLOAT, data);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    return tex;
  }

  // ---------------------------------------------------------------- rendering

  /** Draw the whole frame (the crop region of the preview source) to the canvas. */
  renderPreview(s: RenderSettings, crop: UvRect, draft = false): void {
    if (!this.previewTex) return;
    const w = this.canvas.width;
    const h = this.canvas.height;
    const rect: [number, number, number, number] = [crop.x, crop.y, crop.w, crop.h];
    if (this.profile) {
      this.passTimes = [];
      this.gl.finish();
      this.passStart = performance.now();
    }
    const { look, adjust, stages } = s;
    const frame = `${this.sourceId}|${rect.join(',')}|${w}x${h}`;
    const softKey = `${frame}|${stages.soften ? look.soften : 0}`;
    const grade = JSON.stringify([look, adjust.exposure, adjust.warmth, adjust.shadows, stages.tone, stages.color, s.balance]);
    const devKey = `${softKey}|${grade}`;
    const halOn = stages.halation && look.halation.amount * adjust.halation > 0 && !s.showOriginal;
    const bloomOn = stages.soften && look.bloom.amount > 0 && !s.showOriginal;
    // The halation and bloom maps depend on the crop, not on the canvas size, so a resize keeps them.
    const halKey = `${this.sourceId}|${rect.join(',')}|${grade}|${halOn}|${bloomOn}`;

    // A draft frame (mid-drag on a slow GPU) keeps the previous glow; it is rebuilt on release.
    if ((halOn || bloomOn) && halKey !== this.halKey && !(draft && this.halKey !== '')) {
      if (halOn) this.buildHalation(s, crop, w / h);
      if (bloomOn) this.buildBloom(s, crop, w / h);
      this.halKey = halKey;
    }
    // finish() binds both maps even when their stage is off.
    if (!this.targets.has('halA')) this.target('halA', 4, 4, true);
    if (!this.targets.has('bloomA')) this.target('bloomA', 4, 4, true);
    if (devKey !== this.devKey) {
      this.develop(s, this.previewTex, rect, w, h, w, h, [0, 0, 1, 1], softKey === this.softKey);
      this.softKey = softKey;
      this.devKey = devKey;
    }
    this.finish(s, this.previewTex, rect, w, h, [0, 0, 1, 1], w, h, null);
  }

  /** Block until the GPU has finished drawing the preview. Used to time a frame. */
  sync(): void {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(4));
  }

  /** Forget cached preview stages (after the source changes or export borrows the render targets). */
  private invalidate(): void {
    this.softKey = this.devKey = this.halKey = '';
  }

  /**
   * Prepare for a full-resolution export: builds the frame-wide halation map
   * from the preview source. Call once before rendering tiles.
   */
  beginExport(s: RenderSettings, crop: UvRect, frameAspect: number): void {
    this.invalidate();
    this.buildHalation(s, crop, frameAspect);
    this.buildBloom(s, crop, frameAspect);
  }

  /**
   * Render one tile of the full-resolution frame and read back its inner part.
   *
   * `tile` is a 1:1 bitmap of the padded tile. `pad*` say how much of each side
   * is padding (blur context) to be discarded. `frame*` locate the padded tile
   * inside the full frame, in full-resolution pixels.
   */
  renderTile(
    s: RenderSettings,
    tile: TexImageSource,
    tileW: number,
    tileH: number,
    padLeft: number,
    padTop: number,
    innerW: number,
    innerH: number,
    frameX: number,
    frameY: number,
    frameW: number,
    frameH: number,
    out: Uint8Array,
  ): void {
    const gl = this.gl;
    if (this.tileTex) gl.deleteTexture(this.tileTex);
    this.invalidate(); // tiles reuse the preview's render targets
    this.tileTex = this.uploadSrgb(tile, false);
    const full: [number, number, number, number] = [0, 0, 1, 1];
    const frameRect: [number, number, number, number] = [frameX / frameW, frameY / frameH, tileW / frameW, tileH / frameH];
    this.develop(s, this.tileTex, full, tileW, tileH, frameW, frameH, frameRect);
    const target = this.target('out8', tileW, tileH, false);
    this.finish(
      s,
      this.tileTex,
      full,
      frameW,
      frameH,
      frameRect,
      tileW,
      tileH,
      target,
    );
    // Row 0 of the framebuffer is the top of the image (nothing is flipped off-screen).
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
    gl.readPixels(padLeft, padTop, innerW, innerH, gl.RGBA, gl.UNSIGNED_BYTE, out);
    gl.deleteTexture(this.tileTex);
    this.tileTex = null;
  }

  /** Free the large export targets once tiles are done. */
  endExport(): void {
    for (const name of ['out8']) {
      const t = this.targets.get(name);
      if (t) {
        this.gl.deleteFramebuffer(t.fbo);
        this.gl.deleteTexture(t.tex);
        this.targets.delete(name);
      }
    }
  }

  /** Stages 1 to 4 into the 'dev' target. */
  private develop(
    s: RenderSettings,
    src: WebGLTexture,
    srcRect: [number, number, number, number],
    w: number,
    h: number,
    frameW: number,
    frameH: number,
    frameRect: [number, number, number, number],
    reuseSoftened = false,
  ): void {
    const gl = this.gl;
    const frameLong = Math.max(frameW, frameH);
    const a = this.target('a', w, h, true);
    const b = this.target('b', w, h, true);

    if (!reuseSoftened) {
      // 1. ingest to linear float
      this.use('ingest', a);
      this.bind(0, src);
      this.u1i('ingest', 'u_tex', 0);
      this.u4('ingest', 'u_uvRect', srcRect);
      this.draw('ingest');

      // 2. de-digitize: a light blur sized to the frame, not to the pixel grid
      const sigma = s.look.soften * frameLong;
      if (s.stages.soften && sigma > 0.3) {
        this.blur(a, b, sigma, 0, -1);
        this.blur(b, a, 0, sigma, -1);
      }
    }

    // 3 + 4. tone and colour
    this.use('develop', b);
    this.bind(0, a.tex);
    this.developUniforms(s, [0, 0, 1, 1], true, frameRect, frameW / frameH);
    this.draw('develop');
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }

  /** Stages 5 to 7 from the 'dev' target to the canvas or an 8-bit target. */
  private finish(
    s: RenderSettings,
    src: WebGLTexture,
    srcRect: [number, number, number, number],
    frameW: number,
    frameH: number,
    frameRect: [number, number, number, number],
    w: number,
    h: number,
    target: Target | null,
  ): void {
    const gl = this.gl;
    const dev = this.targets.get('b')!;
    const hal = this.targets.get('halA')!;
    const bloom = this.targets.get('bloomA')!;
    const { look, adjust, stages } = s;
    const frameLong = Math.max(frameW, frameH);

    gl.bindFramebuffer(gl.FRAMEBUFFER, target ? target.fbo : null);
    gl.viewport(0, 0, w, h);
    gl.useProgram(this.programs.final.prog);
    this.bind(0, dev.tex);
    this.bind(1, src);
    this.bind(2, hal.tex);
    this.bind(3, bloom.tex);
    const p = 'final';
    this.u1i(p, 'u_dev', 0);
    this.u1i(p, 'u_src', 1);
    this.u1i(p, 'u_hal', 2);
    this.u1i(p, 'u_bloom', 3);
    this.u1f(p, 'u_bloomAmount', stages.soften ? look.bloom.amount : 0);
    this.u4(p, 'u_srcRect', srcRect);
    this.u4(p, 'u_frameRect', frameRect);
    this.u2(p, 'u_frameAspect', frameW / frameLong, frameH / frameLong);
    this.u1f(p, 'u_frameLong', frameLong);
    this.u1i(p, 'u_flipY', target ? 0 : 1);
    this.u1i(p, 'u_showOriginal', s.showOriginal ? 1 : 0);
    this.u1f(p, 'u_strength', adjust.strength);
    this.u1i(p, 'u_stageHalation', stages.halation ? 1 : 0);
    this.u1i(p, 'u_stageGrain', stages.grain ? 1 : 0);
    this.u1f(p, 'u_halAmount', look.halation.amount * adjust.halation);
    this.u3(p, 'u_halTint', look.halation.tint);
    this.u1f(p, 'u_halThreshold', look.halation.threshold);
    this.u1f(p, 'u_grainAmount', look.grain.amount * adjust.grain);
    this.u1f(p, 'u_grainCells', look.grain.cells);
    this.u1f(p, 'u_grainChroma', look.grain.chroma);
    this.u1f(p, 'u_grainShadows', look.grain.shadows);
    this.u1f(p, 'u_grainHighlights', look.grain.highlights);
    this.draw();
  }

  /**
   * Stage 5 prep: develop a small copy of the whole frame, keep only the
   * highlights, blur them wide. Every tile samples this same map, so halation
   * is continuous across tile seams no matter how wide the glow is.
   */
  private buildHalation(s: RenderSettings, crop: UvRect, frameAspect: number): void {
    const w = frameAspect >= 1 ? HAL_LONG_EDGE : Math.max(1, Math.round(HAL_LONG_EDGE * frameAspect));
    const h = frameAspect >= 1 ? Math.max(1, Math.round(HAL_LONG_EDGE / frameAspect)) : HAL_LONG_EDGE;
    const a = this.target('halA', w, h, true);
    const b = this.target('halB', w, h, true);
    this.use('develop', a);
    this.bind(0, this.previewTex!);
    this.developUniforms(s, [crop.x, crop.y, crop.w, crop.h], false, [0, 0, 1, 1], frameAspect);
    this.draw('halation develop');
    const sigma = Math.max(0.5, s.look.halation.radius * HAL_LONG_EDGE);
    this.blur(a, b, sigma, 0, s.look.halation.threshold);
    this.blur(b, a, 0, sigma, -1);
    // A second, wider pass gives the glow a long soft tail. Ends in halA, which finish() samples.
    this.blur(a, b, sigma * 1.6, 0, -1);
    this.blur(b, a, 0, sigma * 1.6, -1);
  }

  /**
   * Bloom prep: develop a small copy of the whole frame and blur it a little.
   * finish() mixes some of it back in, the way light spreads inside an emulsion.
   */
  private buildBloom(s: RenderSettings, crop: UvRect, frameAspect: number): void {
    const w = frameAspect >= 1 ? BLOOM_LONG_EDGE : Math.max(1, Math.round(BLOOM_LONG_EDGE * frameAspect));
    const h = frameAspect >= 1 ? Math.max(1, Math.round(BLOOM_LONG_EDGE / frameAspect)) : BLOOM_LONG_EDGE;
    const a = this.target('bloomA', w, h, true);
    const b = this.target('bloomB', w, h, true);
    this.use('develop', a);
    this.bind(0, this.previewTex!);
    this.developUniforms(s, [crop.x, crop.y, crop.w, crop.h], false, [0, 0, 1, 1], frameAspect);
    this.draw('bloom develop');
    const sigma = Math.max(0.5, s.look.bloom.radius * BLOOM_LONG_EDGE);
    this.blur(a, b, sigma, 0, -1);
    this.blur(b, a, 0, sigma, -1);
  }

  private blur(from: Target, to: Target, sx: number, sy: number, threshold: number): void {
    this.use('blur', to);
    this.bind(0, from.tex);
    this.u1i('blur', 'u_tex', 0);
    this.u2('blur', 'u_dir', sx > 0 ? 1 / from.w : 0, sy > 0 ? 1 / from.h : 0);
    this.u1f('blur', 'u_sigma', Math.max(sx, sy));
    this.u1f('blur', 'u_threshold', threshold);
    this.u1f('blur', 'u_knee', HAL_KNEE);
    this.draw(`blur ${to.w}x${to.h}`);
  }

  /**
   * @param frameRect Where the output sits inside the whole frame (the lens falloff is centred on the frame).
   * @param frameAspect The whole frame's width over its height.
   */
  private developUniforms(
    s: RenderSettings,
    rect: [number, number, number, number],
    encoded: boolean,
    frameRect: [number, number, number, number],
    frameAspect: number,
  ): void {
    const { look, adjust, stages } = s;
    const p = 'develop';
    this.u1f(p, 'u_vignette', look.vignette);
    this.u4(p, 'u_frameRect', frameRect);
    this.u2(p, 'u_frameAspect', Math.min(1, frameAspect), Math.min(1, 1 / frameAspect));
    this.u1i(p, 'u_tex', 0);
    this.u4(p, 'u_uvRect', rect);
    this.u1i(p, 'u_loadEncoded', encoded ? 1 : 0);
    this.u1i(p, 'u_stageTone', stages.tone ? 1 : 0);
    this.u1i(p, 'u_stageColor', stages.color ? 1 : 0);
    this.u1f(p, 'u_gain', Math.pow(2, look.exposure + adjust.exposure));
    // Warmth trades red against blue around the look's own balance.
    const k = adjust.warmth * 0.16;
    // The photo's own colour correction goes in ahead of the film's balance.
    const bal = s.balance ?? [1, 1, 1];
    this.u3(p, 'u_wb', [look.wb[0] * (1 + k) * bal[0], look.wb[1] * bal[1], look.wb[2] * (1 - k) * bal[2]]);
    this.u1f(p, 'u_contrast', look.contrast);
    this.u1f(p, 'u_pivot', look.pivot);
    this.u1f(p, 'u_knee', look.knee);
    this.u1f(p, 'u_white', look.white);
    this.u1f(p, 'u_keep', look.keep);
    // Shadows: 0 keeps the look's own floor (warm brown-black in every reference set).
    // Positive values swing the floor and the low-mid tint to green-cyan, negative values warmer.
    const t = Math.min(1, Math.abs(adjust.shadows));
    const cool = adjust.shadows >= 0;
    const luma = (c: Vec3) => 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
    const atLuma = (c: Vec3, y: number): Vec3 => {
      const k = y / luma(c);
      return [c[0] * k, c[1] * k, c[2] * k];
    };
    const mix3 = (a: Vec3, b: Vec3): Vec3 => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];
    // A cool floor needs a little level to read as a colour, so it never sits below 0.005.
    const floorTarget = cool ? atLuma([0.55, 1.0, 1.12], Math.max(luma(look.black), 0.005)) : atLuma([1.5, 0.92, 0.6], luma(look.black));
    const tintTarget: Vec3 = cool ? [0.88, 1.03, 1.08] : [1.12, 0.98, 0.84];
    this.u3(p, 'u_black', mix3(look.black, floorTarget));
    this.u3(p, 'u_shadowTint', mix3(look.shadowTint, tintTarget));
    this.u1f(p, 'u_shadowRange', look.shadowRange);
    this.u3(p, 'u_highTint', look.highlightTint);
    this.u1f(p, 'u_sat', look.saturation);
    this.u1f(p, 'u_density', look.density);
    const bands = new Float32Array(24);
    look.bands.forEach((b, i) => {
      bands[i * 3] = (b[0] * Math.PI) / 180;
      bands[i * 3 + 1] = b[1];
      bands[i * 3 + 2] = b[2];
    });
    this.gl.uniform3fv(this.loc(p, 'u_bands'), bands);
    this.gl.uniform1fv(this.loc(p, 'u_centers'), new Float32Array(BAND_CENTERS));
  }

  // ---------------------------------------------------------------- GL plumbing

  private compile(fragSrc: string): Program {
    const gl = this.gl;
    const mk = (type: number, src: string) => {
      const sh = gl.createShader(type)!;
      gl.shaderSource(sh, src);
      gl.compileShader(sh);
      if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
        throw new Error('Shader compile failed: ' + gl.getShaderInfoLog(sh));
      }
      return sh;
    };
    const prog = gl.createProgram()!;
    gl.attachShader(prog, mk(gl.VERTEX_SHADER, VERT));
    gl.attachShader(prog, mk(gl.FRAGMENT_SHADER, fragSrc));
    gl.bindAttribLocation(prog, 0, 'a_pos');
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
      throw new Error('Program link failed: ' + gl.getProgramInfoLog(prog));
    }
    return { prog, uniforms: new Map() };
  }

  private target(name: string, w: number, h: number, float: boolean): Target {
    const gl = this.gl;
    const existing = this.targets.get(name);
    if (existing && existing.w === w && existing.h === h) return existing;
    if (existing) {
      gl.deleteFramebuffer(existing.fbo);
      gl.deleteTexture(existing.tex);
    }
    const tex = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, tex);
    if (float && this.floatTargets) {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, w, h, 0, gl.RGBA, gl.HALF_FLOAT, null);
    } else {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    }
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    const fbo = gl.createFramebuffer()!;
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
    if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
      throw new Error(`Framebuffer '${name}' (${w}x${h}) is incomplete.`);
    }
    const t = { fbo, tex, w, h };
    this.targets.set(name, t);
    return t;
  }

  private use(name: keyof FilmPipeline['programs'], target: Target): void {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
    gl.viewport(0, 0, target.w, target.h);
    gl.useProgram(this.programs[name].prog);
  }

  private bind(unit: number, tex: WebGLTexture): void {
    this.gl.activeTexture(this.gl.TEXTURE0 + unit);
    this.gl.bindTexture(this.gl.TEXTURE_2D, tex);
  }

  private draw(pass = 'final'): void {
    this.gl.drawArrays(this.gl.TRIANGLES, 0, 3);
    if (this.profile) {
      // finish() returns early in Chrome; a one-pixel readback really waits for the pass.
      const gl = this.gl;
      const type = gl.getParameter(gl.IMPLEMENTATION_COLOR_READ_TYPE) as number;
      const format = gl.getParameter(gl.IMPLEMENTATION_COLOR_READ_FORMAT) as number;
      const px = type === gl.UNSIGNED_BYTE ? new Uint8Array(4) : type === gl.FLOAT ? new Float32Array(4) : new Uint16Array(4);
      gl.readPixels(0, 0, 1, 1, format, type, px);
      const now = performance.now();
      this.passTimes.push({ pass, ms: now - this.passStart });
      this.passStart = now;
    }
  }

  private loc(p: keyof FilmPipeline['programs'], name: string): WebGLUniformLocation | null {
    const prog = this.programs[p];
    let l = prog.uniforms.get(name);
    if (l === undefined) {
      l = this.gl.getUniformLocation(prog.prog, name);
      prog.uniforms.set(name, l);
    }
    return l;
  }
  private u1i(p: keyof FilmPipeline['programs'], n: string, v: number) {
    this.gl.uniform1i(this.loc(p, n), v);
  }
  private u1f(p: keyof FilmPipeline['programs'], n: string, v: number) {
    this.gl.uniform1f(this.loc(p, n), v);
  }
  private u2(p: keyof FilmPipeline['programs'], n: string, x: number, y: number) {
    this.gl.uniform2f(this.loc(p, n), x, y);
  }
  private u3(p: keyof FilmPipeline['programs'], n: string, v: readonly number[]) {
    this.gl.uniform3f(this.loc(p, n), v[0], v[1], v[2]);
  }
  private u4(p: keyof FilmPipeline['programs'], n: string, v: readonly number[]) {
    this.gl.uniform4f(this.loc(p, n), v[0], v[1], v[2], v[3]);
  }
}
