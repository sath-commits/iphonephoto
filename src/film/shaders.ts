/**
 * GLSL for the film pipeline. Every intermediate texture holds linear light.
 *
 * STORE/LOAD wrap intermediate reads and writes. With float render targets they
 * do nothing. On devices without them the pipeline falls back to 8-bit targets
 * and these switch to a square-root encoding to keep shadow precision.
 */

export const VERT = /* glsl */ `#version 300 es
in vec2 a_pos;
out vec2 v_uv;
void main() {
  v_uv = a_pos * 0.5 + 0.5;
  gl_Position = vec4(a_pos, 0.0, 1.0);
}`;

const HEAD = (floatTargets: boolean) => /* glsl */ `#version 300 es
precision highp float;
precision highp int;
in vec2 v_uv;
out vec4 o_color;
${
  floatTargets
    ? `#define STORE(c) (c)
#define LOAD(c) (c)`
    : `#define STORE(c) sqrt(clamp(c, 0.0, 1.0))
#define LOAD(c) ((c) * (c))`
}
float luma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }
// How much of a light source a point of the photo is, as shot. White light is judged by
// its luminance. A saturated light, a red tail lamp or a neon sign, is judged by its
// strongest channel, since it can be clipped and still have little luminance.
float lightLevel(vec3 c) {
  float hi = max(c.r, max(c.g, c.b));
  float lo = min(c.r, min(c.g, c.b));
  return mix(luma(c), hi, (hi - lo) / max(hi, 1e-4));
}
`;

/** Stage 1 (GPU half): copy a region of the source into a linear float target. */
export const INGEST = (f: boolean) =>
  HEAD(f) +
  /* glsl */ `
uniform sampler2D u_tex;   // sRGB8 (sampled as linear) or linear float
uniform vec4 u_uvRect;     // xy = offset, zw = scale
void main() {
  vec3 c = texture(u_tex, u_uvRect.xy + v_uv * u_uvRect.zw).rgb;
  o_color = vec4(STORE(c), 1.0);
}`;

/**
 * Separable Gaussian. Used by stage 2 (de-digitize) and stage 5 (halation).
 * With u_threshold >= 0 it also isolates highlights before blurring.
 */
export const BLUR = (f: boolean) =>
  HEAD(f) +
  /* glsl */ `
uniform sampler2D u_tex;
uniform vec2 u_dir;        // one texel along the blur axis, in uv
uniform float u_sigma;     // in texels
uniform float u_threshold; // < 0 disables highlight isolation
uniform float u_knee;
void main() {
  int r = int(min(ceil(u_sigma * 2.5), 24.0));
  float inv = 0.5 / (u_sigma * u_sigma);
  vec3 acc = vec3(0.0);
  float wsum = 0.0;
  for (int i = -r; i <= r; i++) {
    float w = exp(-float(i * i) * inv);
    vec4 t = texture(u_tex, v_uv + u_dir * float(i));
    vec3 c = LOAD(t.rgb);
    if (u_threshold >= 0.0) {
      // Alpha is how much of a light source this point was in the photo as shot (see DEVELOP).
      // Halation comes from what the camera clipped: lamps, the sun, glints. A pale sky
      // that the film has merely brightened is not a light source.
      c *= smoothstep(u_threshold, u_threshold + u_knee, t.a);
    }
    acc += w * c;
    wsum += w;
  }
  o_color = vec4(STORE(acc / wsum), 1.0);
}`;

/** Stages 3 and 4: exposure, tone curve, film colour. Linear in, linear out. */
export const DEVELOP = (f: boolean) =>
  HEAD(f) +
  /* glsl */ `
uniform sampler2D u_tex;
uniform vec4 u_uvRect;
uniform bool u_loadEncoded;   // true when u_tex is an intermediate target

uniform bool u_stageTone;
uniform bool u_stageColor;

uniform float u_gain;         // 2^exposure
uniform vec3 u_wb;
uniform float u_contrast;
uniform float u_pivot;
uniform float u_knee;
uniform float u_white;
uniform float u_keep;
uniform vec3 u_black;
uniform float u_vignette;     // stops of lens falloff at the corners
uniform vec4 u_frameRect;     // where this output sits inside the frame (xy offset, zw scale)
uniform vec2 u_frameAspect;   // frame w,h divided by its long edge

uniform vec3 u_shadowTint;
uniform float u_shadowRange;
uniform vec3 u_highTint;
uniform float u_sat;
uniform float u_density;
uniform vec3 u_bands[8];      // x = hue shift (radians), y = chroma mult, z = lightness mult
uniform float u_centers[8];   // degrees, ascending

vec3 toOklab(vec3 c) {
  float l = 0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b;
  float m = 0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b;
  float s = 0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b;
  l = pow(max(l, 0.0), 1.0 / 3.0);
  m = pow(max(m, 0.0), 1.0 / 3.0);
  s = pow(max(s, 0.0), 1.0 / 3.0);
  return vec3(
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s);
}

vec3 fromOklab(vec3 c) {
  float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
  float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
  float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
  l = l * l * l; m = m * m * m; s = s * s * s;
  return vec3(
     4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}

// Soft-shouldered curve with adjustable slope around a pivot.
vec3 curve(vec3 x) {
  vec3 y = u_pivot * pow(x / u_pivot, vec3(u_contrast));
  float range = u_white - u_knee;
  vec3 over = max(y - u_knee, 0.0);
  vec3 shoulder = u_knee + range * (1.0 - exp(-over / range));
  return mix(y, shoulder, step(u_knee, y));
}

// The curve run on each channel alone squeezes bright colours toward grey, which is how a
// pale sky ends up white. Run on the strongest channel, with the others kept in proportion,
// it holds the colour all the way up. u_keep mixes the two.
vec3 toneCurve(vec3 x) {
  x = max(x, 0.0);
  vec3 each = curve(x);
  float top = max(x.r, max(x.g, x.b));
  vec3 kept = x * (curve(vec3(top)).r / max(top, 1e-5));
  return mix(each, kept, u_keep);
}

// Interpolate the per-hue adjustment for hue h (degrees, 0..360).
vec3 bandAt(float h) {
  if (h < u_centers[0]) h += 360.0;
  vec3 res = u_bands[7];
  for (int i = 0; i < 8; i++) {
    int j = (i + 1) % 8;
    float c0 = u_centers[i];
    float c1 = u_centers[j] + (j == 0 ? 360.0 : 0.0);
    if (h >= c0 && h < c1) {
      float t = smoothstep(0.0, 1.0, (h - c0) / (c1 - c0));
      res = mix(u_bands[i], u_bands[j], t);
    }
  }
  return res;
}

void main() {
  vec3 c = texture(u_tex, u_uvRect.xy + v_uv * u_uvRect.zw).rgb;
  if (u_loadEncoded) c = LOAD(c);
  float shot = lightLevel(c);   // kept in alpha for the halation map

  if (u_stageTone) {
    // Lens falloff: less light reaches the corners of the frame. It goes in ahead of the
    // curve, as light, so corners darken the way underexposed film does.
    vec2 d = (u_frameRect.xy + v_uv * u_frameRect.zw - 0.5) * u_frameAspect;
    float r2 = dot(d, d) / (0.25 * dot(u_frameAspect, u_frameAspect));
    c *= u_gain * u_wb * exp2(-u_vignette * smoothstep(0.25, 1.0, r2));
    c = toneCurve(c);
  }

  if (u_stageColor) {
    // Per-hue shifts and chroma in OKLCh.
    vec3 lab = toOklab(c);
    float chroma = length(lab.yz);
    float hue = atan(lab.z, lab.y);
    vec3 adj = bandAt(mod(degrees(hue), 360.0));
    float gate = smoothstep(0.0, 0.03, chroma);   // leave neutrals alone
    hue += adj.x * gate;
    // A band that mutes a colour mutes it where it is strong. Pale colour, such as an
    // overcast sky, keeps the little it has instead of being scrubbed to grey.
    float muting = smoothstep(0.02, 0.18, chroma);
    float chroma2 = chroma * mix(1.0, adj.y, adj.y < 1.0 ? muting : gate) * u_sat;
    lab.x *= mix(1.0, adj.z, gate * smoothstep(0.0, 0.08, chroma));
    lab.yz = chroma2 * vec2(cos(hue), sin(hue));
    c = max(fromOklab(lab), 0.0);

    // Density-style saturation: push the weaker channels down in log space,
    // so colour gets richer by getting darker, the way dye layers do.
    vec3 d = -log(max(c, 1e-5));
    float dmin = min(d.r, min(d.g, d.b));
    c = exp(-(dmin + (d - dmin) * (1.0 + u_density)));

    // Split toning.
    float y = luma(c);
    float sh = 1.0 - smoothstep(0.0, u_shadowRange, y);
    float hi = smoothstep(0.25, 0.85, y);
    c *= mix(vec3(1.0), u_shadowTint, sh) * mix(vec3(1.0), u_highTint, hi);
  }

  if (u_stageTone) {
    // Lifted toe: blacks sit on a tinted floor instead of zero.
    c = u_black + (1.0 - u_black) * c;
  }

  o_color = vec4(STORE(c), shot);
}`;

/** Stages 5 to 7: add halation, grain, blend with the original, encode to sRGB. */
export const FINAL = (f: boolean) =>
  HEAD(f) +
  /* glsl */ `
uniform sampler2D u_dev;      // developed image (intermediate target)
uniform sampler2D u_src;      // original source, for strength blend and compare
uniform sampler2D u_hal;      // halation map for the whole frame
uniform sampler2D u_bloom;    // softly blurred developed frame
uniform float u_bloomAmount;
uniform vec4 u_srcRect;
uniform vec4 u_frameRect;     // where this output sits inside the frame (xy offset, zw scale)
uniform vec2 u_frameAspect;   // frame w,h divided by its long edge
uniform float u_frameLong;    // frame long edge in output pixels
uniform bool u_flipY;
uniform bool u_showOriginal;
uniform float u_strength;

uniform bool u_stageHalation;
uniform bool u_stageGrain;
uniform float u_halAmount;
uniform float u_halThreshold;
uniform vec3 u_halTint;
uniform float u_grainAmount;
uniform float u_grainCells;
uniform float u_grainChroma;
uniform float u_grainShadows;
uniform float u_grainHighlights;

const float HAL_KNEE = 0.14;   // the same ramp the halation map is built with

uint pcg(uint v) {
  uint s = v * 747796405u + 2891336453u;
  uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
  return (w >> 22u) ^ w;
}

vec4 hash4(ivec2 c, uint seed) {
  uint h = pcg(uint(c.x) + pcg(uint(c.y) + seed));
  uint a = pcg(h);
  uint b = pcg(a);
  uint d = pcg(b);
  return vec4(float(h), float(a), float(b), float(d)) * (1.0 / 4294967295.0);
}

// Random value per cell, spread with a small Gaussian so neighbouring cells
// merge into soft clumps. Returns unit variance in x (shared) and yzw (per channel).
vec4 grainLayer(vec2 p, uint seed) {
  vec2 fl = floor(p);
  ivec2 ip = ivec2(fl);
  vec2 fr = p - fl;
  vec4 acc = vec4(0.0);
  float w2 = 0.0;
  for (int j = -1; j <= 1; j++) {
    for (int i = -1; i <= 1; i++) {
      vec2 d = vec2(float(i), float(j)) + 0.5 - fr;
      float w = exp(-dot(d, d) * 2.0);
      acc += w * (hash4(ip + ivec2(i, j), seed) - 0.5);
      w2 += w * w;
    }
  }
  return acc * inversesqrt(w2 / 12.0);
}

vec3 srgbEncode(vec3 c) {
  c = clamp(c, 0.0, 1.0);
  return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
}

void main() {
  vec2 uv = u_flipY ? vec2(v_uv.x, 1.0 - v_uv.y) : v_uv;
  vec3 orig = texture(u_src, u_srcRect.xy + uv * u_srcRect.zw).rgb;
  vec3 film = LOAD(texture(u_dev, uv).rgb);
  vec2 frameUv = u_frameRect.xy + uv * u_frameRect.zw;

  if (u_stageHalation) {
    // The map holds blurred highlights. Subtract what this pixel already
    // contributes so only the spill past a bright edge is added: a red-orange
    // fringe on the dark side, not a tint over the whole bright area.
    float spread = luma(LOAD(texture(u_hal, frameUv).rgb));
    float own = luma(film) * smoothstep(u_halThreshold, u_halThreshold + HAL_KNEE, lightLevel(orig));
    film += u_halTint * max(spread - own, 0.0) * u_halAmount;
  }

  if (u_bloomAmount > 0.0) {
    // Bloom: part of the light spreads a short way, as it does inside an emulsion. It takes
    // the hard edge off phone detail and lets bright areas glow into their surroundings.
    film = mix(film, LOAD(texture(u_bloom, frameUv).rgb), u_bloomAmount);
  }

  if (u_stageGrain) {
    // Grain lives in frame coordinates, so it is the same pattern and the same
    // size relative to the picture at any output resolution.
    vec2 fp = frameUv * u_frameAspect;
    vec4 g = vec4(0.0);
    float norm = 0.0;
    // layers: x = cells across the long edge relative to u_grainCells, y = weight
    const vec2 layers[3] = vec2[3](vec2(1.0, 0.9), vec2(0.45, 0.4), vec2(3.0, 0.3));
    for (int k = 0; k < 3; k++) {
      float cells = u_grainCells * layers[k].x;
      float pxPerCell = u_frameLong / cells;
      // Finer than a pixel: sample at pixel pitch and scale down, which is what
      // area-averaging the real grain would do.
      float fade = min(1.0, pxPerCell);
      float eff = min(cells, u_frameLong);
      float w = layers[k].y * fade;
      norm += layers[k].y * layers[k].y;
      if (w > 0.02) g += w * grainLayer(fp * eff, uint(k) * 7919u + 17u);
    }
    g *= inversesqrt(norm);
    float cm = u_grainChroma;
    vec3 grain = mix(vec3(g.x), g.yzw, cm) * inversesqrt((1.0 - cm) * (1.0 - cm) + cm * cm);

    // Apply in a display-encoded domain so the strength reads evenly, with an
    // envelope that peaks in the midtones.
    vec3 enc = pow(max(film, 0.0), vec3(1.0 / 2.2));
    float l = luma(enc);
    float env = mix(u_grainShadows, 1.0, smoothstep(0.02, 0.32, l));
    env *= mix(1.0, u_grainHighlights, smoothstep(0.55, 0.95, l));
    enc += grain * u_grainAmount * env;
    film = pow(max(enc, 0.0), vec3(2.2));
  }

  vec3 outc = u_showOriginal ? orig : mix(orig, film, u_strength);
  o_color = vec4(srgbEncode(outc), 1.0);
}`;
