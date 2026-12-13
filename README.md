# Negative

A web app that makes phone photos look like 35mm colour negative film. Everything runs in the browser with WebGL2. Photos never leave the device.

Four looks, each tuned to a set of real film scans:

| Look | Character |
|---|---|
| Alpine | Mountain and forest film. Cream highlights, olive greens, pale cyan skies. |
| Riviera | Vivid lake film. True blacks, turquoise water, dense greens. The punchiest of the four. |
| Dune | Golden and earthy. Heavy warm balance, brown shadows, matte whites. |
| Coast | Sun-bleached seaside. Dusty teal sky, ochre, peach whites, low contrast. |

What you can do with it:

- Add one photo or a whole batch (file picker, drag and drop, or paste). A strip of thumbnails lets you move between them, add more, or remove one.
- Pick a look. Each look button shows your own photo in that look.
- Adjust Strength, Exposure, Warmth, Shadows, Grain and Halation, and switch on a 3:2 crop. On a phone one slider shows at a time, picked from a row of six, so the photo stays large. Wide screens show all six. The arrow beside a slider resets it.
- Press and hold the photo, or the "Hold to compare" button, to see the original.
- Export the current photo or all of them. Settings are shared across the batch. On a phone the files go to the share sheet (Save Image); on a computer a single photo downloads as a JPEG and a batch as one ZIP. A long batch can be stopped part-way and keeps what it finished.
- "How it works" in the top bar explains the looks and every control.

The first screen explains the app, with a before/after you can drag and a sample photo to try.

The Shadows slider sits at "film" by default, which is the warm brown-black floor the scans have. Slide right for cool green-cyan shadows, left for warmer.

## Run it

Needs Node 18 or newer.

```bash
npm install
```

```bash
npm run dev
```

Open the address Vite prints. To try it on a phone on the same Wi-Fi, use the Network address.

Production build:

```bash
npm run build
```

The output is a static site in `dist/`.

## Deploy to Vercel

No configuration is needed. Vercel detects Vite and uses `npm run build` with `dist` as the output folder.

From the dashboard: import the repository and accept the defaults.

From the command line:

```bash
npx vercel --prod
```

## Photos stay out of this repo

The repo is public, so `.gitignore` blocks every image file, with one exception: `public/demo/before.jpg`, a stock photo from Unsplash used for the landing screen and the "try the sample" button, and `public/demo/after.jpg`, its Alpine version (rebuild it with `node scripts/make-demo.cjs`). To tune or test, put your own files here on your machine:

- `reference/<look>/` holds the film scans for that look (`alpine`, `riviera`, `dune`, `coast`). `reference/NOTES.md` records what was measured from them.
- `samples/` holds ordinary phone photos to run through the pipeline.

## How it works

Processing is in linear light on 16-bit float render targets, in this order:

1. Decode JPEG, PNG or HEIC with EXIF rotation applied, sRGB to linear.
2. Soften: a light blur sized to the frame, to take the edge off phone sharpening.
3. Exposure, then a film tone curve with a soft shoulder and a lifted, tinted black floor.
4. Colour: white balance, per-hue shifts in OKLCh (eight hue bands), density-style saturation, split toning.
5. Halation: bright areas are isolated, blurred wide, tinted red-orange, and only the spill past bright edges is added back.
6. Grain: procedural, sized relative to frame width, mostly luminance, strongest in midtones.
7. Encode to sRGB, optional 3:2 crop.

The preview renders at screen resolution. Export re-decodes the original and renders it in tiles of at most 2048×1024, so a 48MP photo comes out at its original size. Where the browser can't hold a canvas that large (iOS), a built-in streaming JPEG encoder takes over.

The preview caches each stage, so a slider only redoes the work it affects. On a slow GPU it also drops resolution while a slider is moving and sharpens on release.

The pipeline also accepts scene-linear float input (`FilmPipeline.setPreviewSourceLinear`), which is the hook for a RAW/DNG decoder later.

Code map:

- `src/film/looks.ts`: every constant for the four looks. This is the file to edit when tuning.
- `src/film/shaders.ts`: the four fragment shaders.
- `src/film/pipeline.ts`: render passes, caching, tile rendering.
- `src/film/export.ts`, `src/film/jpeg.ts`: tiled export and the streaming JPEG encoder.
- `src/film/decode.ts`: file decoding, with a HEIC fallback loaded only when needed.
- `src/main.ts`, `src/ui.css`, `index.html`: the interface, the photo list, batch export and saving.
- `src/zip.ts`: a small store-only ZIP writer for batch downloads.

Fonts (Fraunces and Hanken Grotesk) are bundled with the site, so the page makes no requests to anyone else.

Debug flags in the URL:

- `?debug` shows a checkbox per stage and a timing readout.
- `?stages=soften,tone` turns on only the listed stages. `?stages=` is a straight pass-through.
- `?look=coast` starts on a given look.

## Tuning and checks

These use Playwright with Chromium at a 390×844 phone viewport. Playwright is not in `package.json`; install it (`npm i -D playwright`, then `npx playwright install chromium`) if your machine doesn't have it.

| Command | What it does |
|---|---|
| `npm run tune` | Runs every photo in `samples/` through every look. Output in `out/tune/<look>/`. Options: `--look alpine,dune`, `--only <name>`, `--edge 2048`, `--crop`, `--in <folder>`. |
| `npm run grid` | Builds a comparison sheet per look in `out/grid/`: film scans, app output, phone originals. Run `tune` first. |
| `node scripts/check-roundtrip.cjs <photo>` | Pass-through export. Fails if the output size differs from the input. Add `--encoder` to force the streaming encoder, `--maxtex=1024` to force small tiles. |
| `node scripts/check-stages.cjs <photo>` | Switches each stage off in turn and reports how much the picture changes. |
| `node scripts/check-ui.cjs <photo> [more]` | Checks that every control is within thumb reach with a 44px touch target, and that a slider move reaches the screen in under 100 ms. Give several photos to check the batch layout. |
| `node scripts/check-batch.cjs <photo> <photo> [more]` | Loads a batch, exports it, and checks that each file is full size and identical to exporting that photo alone, that the ZIP unzips, and that switching, removing and the sample photo work. |
| `node scripts/make-demo.cjs [look]` | Rebuilds the film half of the landing screen's before/after. |

The tuning loop: edit `src/film/looks.ts`, run `tune` and `grid`, compare the middle row of each sheet with the top row.

## What has and hasn't been tested

Tested in headless Chromium at phone size:

- A 48MP photo (8064×6048) exports at its original dimensions through both the canvas path and the streaming encoder.
- EXIF-rotated portrait photos export upright.
- Each of the five stages changes the picture when switched off.
- Every control is in the lower 60% of a 390×844 screen with a 44px target, and nothing scrolls, with one photo and with five.
- A batch of three exports one full-size JPEG per photo, each identical to exporting that photo on its own, and the ZIP unzips cleanly. Stopping a batch part-way keeps the finished photos.
- Slider moves reach the screen in 17 to 36 ms. This was on a software renderer with the low-resolution draft mode active, so it is a floor for what a phone should do, not a phone measurement.

Not tested:

- A real iPhone in Safari. Memory limits there are the most likely place for a full-resolution export to fail, and a big batch holds every finished JPEG in memory until it is saved.
- The share sheet. The test browser has none, so saving on a phone was only exercised with a stand-in. Whether iOS accepts a dozen large files in one share is unknown; if it refuses, the app falls back to a ZIP download.
- HEIC input. The code path exists (native decode on Safari, a WebAssembly decoder elsewhere) but no HEIC file has been run through it.
- The 8-bit fallback used when a GPU can't render to float textures.

Known limits: exported JPEGs carry no EXIF data, and wide-gamut (Display P3) photos are converted to sRGB.

## Three tuning changes to try next

1. **Lift backlit faces.** People standing against a bright sky stay dark in every look, because film contrast deepens what the phone already underexposed. A gentle lift in the lower midtones only (raise the tone curve between the black floor and the pivot, leave the floor itself alone) would help skin without flattening the picture. Start in `toneCurve` in `shaders.ts` and expose the amount per look.

2. **Protect skin in Riviera, and make Dune's warmth relative.** Riviera's saturation and density push skin toward orange. Narrowing the orange band or lowering its chroma while keeping blue and green strong should hold the look on landscapes and calm it on people. Dune adds a fixed warm balance, which is too much on photos that are already warm (indoor tungsten light). Scaling its white balance by how warm the input's midtones already are would even that out.

3. **Measure grain for Dune and Coast from real frames.** Their reference images are collages of small tiles, so grain size and strength could not be measured and were scaled down from Alpine. One full-resolution scan from each set would be enough to set `grain.amount`, `grain.cells` and the shadow and highlight falloff properly. The same scans would settle whether halation should stay on by default, since none of the current references shows it clearly.
