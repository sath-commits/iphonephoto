/**
 * Looks. Every look is a set of constants for the same shader pipeline.
 * All colour values are in linear light unless a comment says otherwise.
 * Tune here; nothing in the shaders is look-specific.
 */

/** Hue band order. Centres are OKLCh hue angles in degrees (see BAND_CENTERS). */
export const BAND_NAMES = ['red', 'orange', 'yellow', 'green', 'aqua', 'blue', 'purple', 'magenta'] as const;
export const BAND_CENTERS = [25, 55, 100, 140, 195, 255, 305, 345];

/** [hue shift in degrees, chroma multiplier, lightness multiplier] */
export type Band = [number, number, number];

export interface Look {
  id: string;
  name: string;
  blurb: string;

  // Stage 2: de-digitize
  /** Gaussian sigma as a fraction of the frame's long edge. */
  soften: number;

  // Stage 3: exposure and tone
  /** Exposure offset in stops, applied before the curve. */
  exposure: number;
  /** White balance multipliers, applied before the curve. */
  wb: [number, number, number];
  /** Slope of the curve around the pivot (1 = unchanged). */
  contrast: number;
  /** Linear value that the contrast pivots around. */
  pivot: number;
  /** Linear value where the shoulder starts to bend. */
  knee: number;
  /** Linear value the shoulder approaches but never reaches. */
  white: number;
  /** How much of their colour bright areas keep through the shoulder: 0 fades them toward grey, 1 holds it all. */
  keep: number;
  /** Black floor per channel, linear. Sets how far above pure black the darkest tone sits, and its tint. */
  black: [number, number, number];
  /** Lens falloff: how many stops darker the corners of the frame are than its middle. */
  vignette: number;

  // Stage 4: film colour
  /** Tint multiplied into shadows and low midtones. */
  shadowTint: [number, number, number];
  /** Linear luminance below which the shadow tint is fully applied / fades out. */
  shadowRange: number;
  /** Tint multiplied into highlights. */
  highlightTint: [number, number, number];
  /** Global chroma multiplier (OKLCh). */
  saturation: number;
  /** Subtractive saturation: >0 makes saturated colours denser and darker. */
  density: number;
  /** Per-hue adjustments in BAND_NAMES order. */
  bands: Band[];

  // Stage 5: bloom and halation
  /** Light spreading a short way inside the film. Softens phone detail and makes brights glow. */
  bloom: {
    /** Share of the light that spreads, 0 to 1. */
    amount: number;
    /** Blur sigma as a fraction of the frame's long edge. */
    radius: number;
  };
  halation: {
    amount: number;
    /**
     * How bright a point has to be in the photo as shot (linear, 0 to 1) before it starts
     * to bleed. It counts fully as a light source 0.14 above this, so 0.86 means "clipped".
     */
    threshold: number;
    /** Blur sigma as a fraction of the frame's long edge. */
    radius: number;
    tint: [number, number, number];
  };

  // Stage 6: grain
  grain: {
    /** Standard deviation in display-encoded units at midtones, once the frame is 2600px or wider. */
    amount: number;
    /** Fine grain cells across the frame's long edge. */
    cells: number;
    /** 0 = pure luminance grain, 1 = fully independent per channel. */
    chroma: number;
    /** Relative strength in deep shadows and in highlights (midtones are 1). */
    shadows: number;
    highlights: number;
  };
}

const B = (shift = 0, chroma = 1, light = 1): Band => [shift, chroma, light];

/**
 * Moss. Tuned to reference/alpine: muted mountain and forest scans.
 * Olive greens, pale cyan skies, cream highlights, warm brown-black floor.
 */
const alpine: Look = {
  id: 'alpine',
  name: 'Moss',
  blurb: 'Muted mountain film. Olive greens, pale cyan sky.',
  soften: 0.00055,
  exposure: 0.1,
  wb: [1.04, 1.0, 0.93],
  contrast: 1.16,
  pivot: 0.19,
  knee: 0.42,
  white: 0.92,
  keep: 0.6,
  black: [0.0046, 0.0036, 0.0031],
  vignette: 0.4,
  shadowTint: [0.95, 1.02, 1.02],
  shadowRange: 0.22,
  highlightTint: [1.03, 1.0, 0.93],
  saturation: 0.98,
  density: 0.2,
  bands: [
    B(4, 0.88, 1.0), // red
    B(2, 0.88, 1.0), // orange
    B(-4, 1.0, 0.98), // yellow
    B(-12, 0.8, 0.92), // green -> olive
    B(-6, 0.7, 1.0), // aqua
    B(-28, 0.5, 1.08), // blue -> pale cyan
    B(-12, 0.65, 1.0), // purple
    B(0, 0.85, 1.0), // magenta
  ],
  bloom: { amount: 0.1, radius: 0.004 },
  halation: { amount: 0.5, threshold: 0.86, radius: 0.006, tint: [1.0, 0.3, 0.08] },
  grain: { amount: 0.034, cells: 2600, chroma: 0.28, shadows: 0.45, highlights: 0.28 },
};

/**
 * Lagoon. Tuned to reference/riviera: saturated lake scans.
 * Turquoise sky and water, golden greens, hot oranges, true blacks, strong contrast.
 */
const riviera: Look = {
  id: 'riviera',
  name: 'Lagoon',
  blurb: 'Vivid lake film. Turquoise water, golden greens.',
  soften: 0.0005,
  exposure: 0.0,
  wb: [1.0, 1.0, 1.0],
  contrast: 1.24,
  pivot: 0.2,
  knee: 0.45,
  white: 0.96,
  keep: 0.6,
  black: [0.0012, 0.0012, 0.0014],
  vignette: 0.4,
  shadowTint: [0.96, 1.0, 1.05],
  shadowRange: 0.12,
  highlightTint: [1.0, 1.0, 1.0],
  saturation: 1.08,
  density: 0.34,
  bands: [
    B(4, 0.9, 1.0), // red -> orange-red
    B(-2, 0.88, 1.02), // orange
    B(-4, 1.04, 0.98), // yellow -> gold
    B(-4, 1.0, 0.9), // green, dense
    B(6, 0.85, 1.03), // aqua
    B(-34, 0.72, 1.08), // blue -> turquoise
    B(-20, 0.82, 1.0), // purple
    B(0, 0.95, 1.0), // magenta
  ],
  bloom: { amount: 0.08, radius: 0.004 },
  halation: { amount: 0.4, threshold: 0.86, radius: 0.006, tint: [1.0, 0.3, 0.08] },
  grain: { amount: 0.03, cells: 2600, chroma: 0.36, shadows: 0.6, highlights: 0.25 },
};

/**
 * Ochre. Tuned to reference/dune: golden-hour interiors and terraces.
 * Heavy warm balance, brown shadows, matte off-white highlights, quiet greens and blues.
 */
const dune: Look = {
  id: 'dune',
  name: 'Ochre',
  blurb: 'Golden and earthy. Brown shadows, matte whites.',
  soften: 0.0004,
  exposure: 0.08,
  wb: [1.17, 0.975, 0.76],
  contrast: 1.2,
  pivot: 0.2,
  knee: 0.36,
  white: 0.84,
  keep: 0.5,
  black: [0.0022, 0.001, 0.0004],
  vignette: 0.4,
  shadowTint: [1.14, 0.97, 0.8],
  shadowRange: 0.2,
  highlightTint: [0.98, 1.01, 1.08],
  saturation: 0.97,
  density: 0.34,
  bands: [
    B(8, 0.88, 1.0), // red -> terracotta
    B(0, 0.9, 1.0), // orange
    B(-12, 0.9, 0.98), // yellow -> ochre
    B(-20, 0.62, 0.9), // green -> olive
    B(-4, 0.4, 1.04), // aqua
    B(-18, 0.3, 1.08), // blue -> grey-blue
    B(-10, 0.5, 1.0), // purple
    B(4, 0.8, 1.0), // magenta
  ],
  bloom: { amount: 0.1, radius: 0.004 },
  halation: { amount: 0.25, threshold: 0.86, radius: 0.007, tint: [1.0, 0.42, 0.14] },
  grain: { amount: 0.02, cells: 2800, chroma: 0.2, shadows: 0.4, highlights: 0.2 },
};

/**
 * Salt. Tuned to reference/coast: bright seaside town frames.
 * Dusty teal sky, ochre and sand, peach-white walls that never hit pure white.
 */
const coast: Look = {
  id: 'coast',
  name: 'Salt',
  blurb: 'Sun-bleached seaside. Dusty teal, sand, peach whites.',
  soften: 0.00045,
  exposure: 0.18,
  wb: [1.03, 1.0, 0.95],
  contrast: 1.18,
  pivot: 0.19,
  knee: 0.34,
  white: 0.8,
  keep: 0.5,
  black: [0.0026, 0.0015, 0.0008],
  vignette: 0.35,
  shadowTint: [1.1, 0.98, 0.86],
  shadowRange: 0.16,
  highlightTint: [1.075, 0.975, 0.935],
  saturation: 1.04,
  density: 0.36,
  bands: [
    B(6, 0.88, 1.0), // red
    B(0, 0.9, 1.0), // orange
    B(-14, 1.02, 0.98), // yellow -> ochre
    B(-18, 0.68, 0.92), // green -> olive
    B(4, 0.62, 1.0), // aqua
    B(-22, 0.48, 1.04), // blue -> dusty teal
    B(-14, 0.62, 1.0), // purple
    B(0, 0.85, 1.0), // magenta
  ],
  bloom: { amount: 0.1, radius: 0.004 },
  halation: { amount: 0.3, threshold: 0.86, radius: 0.006, tint: [1.0, 0.36, 0.12] },
  grain: { amount: 0.024, cells: 2700, chroma: 0.25, shadows: 0.45, highlights: 0.3 },
};

/**
 * Graphite. Black and white, tuned by eye (no reference scans yet).
 * Silver-print contrast, a yellow-filter sky (blue goes darker, skin a touch lighter),
 * neutral glow instead of red halation, heavier grain.
 */
const station: Look = {
  id: 'station',
  name: 'Graphite',
  blurb: 'Black and white. Deep sky, bright skin, heavy grain.',
  soften: 0.00045,
  exposure: 0.12,
  wb: [1.0, 1.0, 1.0],
  contrast: 1.24,
  pivot: 0.19,
  knee: 0.44,
  white: 0.92,
  keep: 0,
  black: [0.002, 0.002, 0.002],
  vignette: 0.5,
  shadowTint: [1.0, 1.0, 1.0],
  shadowRange: 0.15,
  highlightTint: [1.012, 1.0, 0.98],
  saturation: 0.0,
  density: 0.0,
  bands: [
    B(0, 1.0, 1.04), // red
    B(0, 1.0, 1.08), // orange: skin
    B(0, 1.0, 1.04), // yellow
    B(0, 1.0, 0.98), // green
    B(0, 1.0, 0.9), // aqua
    B(0, 1.0, 0.8), // blue: darker sky
    B(0, 1.0, 0.88), // purple
    B(0, 1.0, 0.98), // magenta
  ],
  bloom: { amount: 0.1, radius: 0.004 },
  halation: { amount: 0.3, threshold: 0.86, radius: 0.007, tint: [1.0, 1.0, 1.0] },
  grain: { amount: 0.04, cells: 2300, chroma: 0.0, shadows: 0.6, highlights: 0.35 },
};

/**
 * Linen. Soft film for people, tuned by eye (no reference scans yet).
 * Low contrast, open shadows, a little bright, skin kept light and unsaturated,
 * quiet greens and a pale sky.
 */
const garden: Look = {
  id: 'garden',
  name: 'Linen',
  blurb: 'Soft and gentle. Kind to faces, quiet greens.',
  soften: 0.00055,
  exposure: 0.22,
  wb: [1.02, 1.0, 0.975],
  contrast: 1.06,
  pivot: 0.19,
  knee: 0.4,
  white: 0.93,
  keep: 0.5,
  black: [0.0034, 0.0031, 0.0031],
  vignette: 0.3,
  shadowTint: [1.0, 1.0, 1.01],
  shadowRange: 0.18,
  highlightTint: [1.025, 1.0, 0.965],
  saturation: 1.0,
  density: 0.1,
  bands: [
    B(5, 0.84, 1.0), // red -> softer, less magenta in lips and cheeks
    B(0, 0.86, 1.04), // orange: skin, lighter and a little less saturated
    B(-4, 0.92, 1.0), // yellow
    B(-8, 0.82, 0.98), // green, quiet
    B(-4, 0.8, 1.02), // aqua
    B(-10, 0.8, 1.05), // blue -> paler, slightly cyan
    B(-8, 0.78, 1.0), // purple
    B(4, 0.85, 1.0), // magenta
  ],
  bloom: { amount: 0.16, radius: 0.004 },
  halation: { amount: 0.3, threshold: 0.86, radius: 0.006, tint: [1.0, 0.36, 0.14] },
  grain: { amount: 0.024, cells: 2700, chroma: 0.25, shadows: 0.45, highlights: 0.28 },
};

/**
 * Ember. Night film, tuned by eye (no reference scans yet).
 * Balanced for warm lamps, so shadows go blue-green while lights stay warm.
 * Deep blacks, strong red glow around lights, coarse grain.
 */
const avenue: Look = {
  id: 'avenue',
  name: 'Ember',
  blurb: 'Night film. Cool shadows, warm lights that glow.',
  soften: 0.0005,
  exposure: 0.1,
  wb: [0.9, 1.0, 1.15],
  contrast: 1.2,
  pivot: 0.18,
  knee: 0.46,
  white: 0.94,
  keep: 0.6,
  black: [0.0018, 0.0024, 0.0034],
  vignette: 0.5,
  shadowTint: [0.9, 1.0, 1.08],
  shadowRange: 0.16,
  highlightTint: [1.05, 1.0, 0.95],
  saturation: 1.0,
  density: 0.28,
  bands: [
    B(2, 0.92, 1.0), // red
    B(0, 0.84, 1.0), // orange
    B(-6, 0.92, 1.0), // yellow
    B(12, 0.86, 0.96), // green -> teal
    B(4, 0.98, 1.0), // aqua
    B(-6, 0.98, 1.0), // blue
    B(-6, 0.95, 1.0), // purple
    B(0, 1.05, 1.0), // magenta
  ],
  bloom: { amount: 0.14, radius: 0.004 },
  halation: { amount: 0.65, threshold: 0.84, radius: 0.009, tint: [1.0, 0.26, 0.07] },
  grain: { amount: 0.04, cells: 2400, chroma: 0.35, shadows: 0.7, highlights: 0.25 },
};

/**
 * Acacia. Tuned to a set of safari film scans: bright open grassland in daylight.
 * Light, airy sky that leans cyan, vivid yellow-green grass, warm red earth,
 * and grain you can see in the sky.
 */
const acacia: Look = {
  id: 'acacia',
  name: 'Acacia',
  blurb: 'Bright safari film. Lime grass, light cyan sky, red earth.',
  soften: 0.0005,
  exposure: 0.18,
  wb: [1.02, 1.0, 0.97],
  contrast: 1.16,
  pivot: 0.18,
  knee: 0.4,
  white: 0.96,
  keep: 0.6,
  black: [0.0016, 0.0018, 0.0022],
  vignette: 0.5,
  shadowTint: [0.98, 1.0, 1.02],
  shadowRange: 0.16,
  highlightTint: [1.02, 1.0, 0.97],
  saturation: 1.08,
  density: 0.18,
  bands: [
    B(4, 0.88, 1.0), // red -> a little toward orange: earth, giraffe
    B(0, 0.82, 1.02), // orange
    B(2, 1.15, 1.03), // yellow: dry grass stays golden but richer
    B(-4, 1.32, 1.06), // green -> yellow-green, much more saturated, brighter
    B(-2, 1.0, 1.04), // aqua
    B(-18, 0.68, 1.12), // blue -> lighter, toward cyan, less saturated
    B(-10, 0.75, 1.04), // purple
    B(0, 0.95, 1.0), // magenta
  ],
  bloom: { amount: 0.1, radius: 0.004 },
  halation: { amount: 0.3, threshold: 0.86, radius: 0.006, tint: [1.0, 0.34, 0.1] },
  grain: { amount: 0.036, cells: 2600, chroma: 0.35, shadows: 0.55, highlights: 0.4 },
};

/** The looks the web app offers. */
export const LOOKS: Look[] = [alpine, riviera, dune, coast];

/**
 * Every look, including the ones only the iPhone app offers. They live here so they can
 * be rendered and tuned with the same scripts (`?look=station`, `npm run tune`),
 * but the web picker does not show them yet.
 */
export const ALL_LOOKS: Look[] = [...LOOKS, station, garden, avenue, acacia];

export function lookById(id: string): Look {
  return ALL_LOOKS.find((l) => l.id === id) ?? LOOKS[0];
}
