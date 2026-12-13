# Reference look notes

Seven 35mm scans, 2048px on the long edge, all 3:2 with a black rebate strip on the left.
Observations are from viewing each frame plus measurements (8-bit sRGB values, borders trimmed).
These notes are the tuning target. Where they disagree with the written brief, the scans win.

## Per image

| # | Scene | What stands out |
|---|-------|-----------------|
| 01 | Outhouse, Tetons, overcast | Bright and airy. Clouds top out at 238 warm off-white with full detail. Mountains are a hazy slate blue. Dirt and wood are warm tan. |
| 02 | Deer in forest | Dense, contrasty. Yellow-green foliage glows where backlit. Shadows very deep (1% at 10). Sky gaps between trees blow to pure white. Heaviest grain of the set. |
| 03 | Hazy lake from above | Low contrast in the distance, strong silhouette in front. Sky is a warm cream (235/228/214). Lake and haze are teal. Tree silhouette is a warm near-black. |
| 04 | Forest trail | Greens are dark olive. Bark and path are orange-tan. Sky behind trees is clipped white. Soft detail in needles. |
| 05 | Road and cliffs | Dark conifers sit at 25 to 40, brownish. Cliffs are pinkish beige. Sky is pale cyan, clouds cream. |
| 06 | Bison plain | Big desaturated cyan sky (hue 188). Grass is gold-yellow, well saturated. Whole frame is mid-density, nothing near white. |
| 07 | Cabin and Tetons | Same day as 01. Log shadows are warm brown-black. Mountains blue-grey, cloud tops 226. |

## Tone

- **Black point is lifted.** Darkest 0.1% sits at 21 to 24 in five of seven frames (4 to 10 in 02 and 03). Nothing reaches 0 outside the rebate.
- **White point is held down.** Cloud tops land at 226 to 242, not 255. The exception is backlit sky seen through trees (02, 04), which clips to 255.
- Midtones are fairly dense. Forest medians sit around 82 to 86, open scenes 140 to 190.
- Shoulder is long and gentle: clouds keep separation between 205 and 240.

## Color

- **Overall balance is warm.** Neutral-ish midtones run R minus B of +16 to +24.
- **Highlights are warm cream.** Top 1% runs R minus B of +8 to +25 (e.g. 246/239/230).
- **Deep shadows are warm, not cool.** In every frame the darkest 3% has blue as the lowest channel: 45/32/26, 18/10/7, 34/23/20, 32/23/19. It reads as a red-brown black. This contradicts the brief ("slightly cool, green-cyan").
- **The cool cast lives in the midtones**, in haze, water, distant ridges and sky. 03 mid: 103/115/112. 06 mid: 125/148/143.
- **Greens are olive.** Foliage hue sits at 83 to 84 degrees (yellow-green), saturation 0.38 to 0.47, and dark (value about 0.33). Phone green is usually 100 to 130 degrees and brighter.
- **Blues are cyan and muted.** Sky hue 188 to 200 degrees, saturation only 0.15 to 0.25. Phone sky is usually 210 to 220 degrees and much more saturated.
- Yellows and oranges (grass, bark, deer) stay rich. Saturated areas are darker than the same hue would be on a phone.

## Grain

- Clearly visible at fit-to-screen size in skies and haze, not only at 100%.
- **Mostly luminance.** Chroma noise is about 15 to 20% of the luma noise. Per-channel variation exists but is small.
- **Peaks in the midtones** (luma 0.3 to 0.7): about 6 to 10 levels of standard deviation in flat areas. Drops to 2 to 3 levels in highlights above 0.85 and in the deepest shadows below 0.15.
- Fine and slightly clumped: neighbouring-pixel correlation of 0.2 to 0.3 at 2048px wide, near zero by 3px. Grain size is roughly 1/1500 of the frame width.

## Sharpness

- Soft, natural edges. No overshoot or bright outline on ridgelines or tree silhouettes against sky.
- Fine texture (needles, grass) resolves as mass rather than individual strands.
- 02 has real lens blur front and back, which a phone photo won't have.

## Halation

- Not clearly visible at this scan size. There may be a faint warm bleed where clipped sky meets dark branches in 02 and 04, but I can't separate it from lens flare. Keep the default very subtle.

## What this changes versus the brief

1. Shadow tint: warm brown-black floor, with the cool cyan cast pushed into the lower midtones instead.
2. Grain: luma-dominant with a small per-channel component, peaking in midtones and falling off in both the deepest shadows and the highlights.
3. Highlight clipping: clouds must hold below white, but a blown backlit sky is consistent with the roll and shouldn't be forced grey.

## Update: four reference sets, four looks

The scans now live in one folder per look. Each look in `src/film/looks.ts` is tuned to its own folder.

| Folder | Look | What the scans show |
|---|---|---|
| `alpine/` | Alpine | The seven mountain and forest scans described above. |
| `riviera/` | Riviera | Lake Como scans. True blacks (0), whites 240 to 250, strong contrast, high saturation. Sky and water are bright turquoise (HSV hue ~195, sat ~.45 to .5). Foliage is dense, dark and properly green (hue 106 to 145), not olive. Oranges run hot. Grain is visible, strongest in shadows. |
| `dune/` | Dune | Golden-hour collages. Heavy warm balance: shadows and mids sit 40 to 75 levels warmer in red than blue, and red leads green by about 2:1, so the cast is orange rather than yellow. Whites are matte and near neutral, capped around 225. Shadows are warm brown, close to black. Greens are olive (hue ~73). Blues are pale and grey (sat ~.2). Little grain. |
| `coast/` | Coast | Seaside town collages. Whites capped around 205 to 220 with a peach tint (red 11 to 18 above blue). Sky is dusty teal (hue 198 to 203, sat .29 to .36, value ~.66). Shadows are warm brown. Lower contrast than the others, fine grain. |
| `other/` | none | One night shot (kiosk under a palm). Teal-black sky and orange glow come from the light in the scene, which a grade can't add to a daytime photo, so it has no look. |

Caveats on the collage sets (`dune/`, `coast/`): the tiles are small, so grain and sharpness can't be measured from them, and the white gutters between tiles inflate the highlight numbers a little. Colour and tone targets came from the tiles; grain for those two looks is a scaled-down copy of Alpine's.

### Where the scans disagree with the brief

- Shadows: the brief asks for cool green-cyan shadows. Every set has warm brown-black in the deepest shadows, with the cool cast showing up one step higher, in lower midtones and haze. The looks follow the scans.
- Halation: not clearly visible in any scan. It is implemented and on by default at a low level, added only as spill past bright edges.
