# Negative

Makes phone photos look like 35mm colour negative film. There are two versions in this repo: a web app (WebGL2, runs in the browser) and an iPhone app in `ios/` (a film camera plus a lab for photos you already took). Photos never leave the device in either one.

This page covers the web app first. The iPhone app has [its own section](#the-iphone-app).

Four looks, each tuned to a set of real film scans:

| Look | Character |
|---|---|
| Moss | Mountain and forest film. Cream highlights, olive greens, pale cyan skies. |
| Lagoon | Vivid lake film. True blacks, turquoise water, dense greens. The punchiest of the four. |
| Ochre | Golden and earthy. Heavy warm balance, brown shadows, matte whites. |
| Salt | Sun-bleached seaside. Dusty teal sky, sand, peach whites. |

The films were first called Alpine, Riviera, Dune and Coast. Those are still their ids, so file names, export names, `?look=` and the `reference/` folders use the old words.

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

The repo is public, so `.gitignore` blocks every image file, with a few exceptions: `public/demo/before.jpg`, a stock photo from Unsplash used for the landing screen and the "try the sample" button; `public/demo/after.jpg`, its Moss version (rebuild it with `node scripts/make-demo.cjs`); the iPhone app's icon; and the copies of that same stock photo in `ios/NegativeTests/` that the iPhone tests compare against. To tune or test, put your own files here on your machine:

- `reference/<look>/` holds the film scans for that look (`alpine`, `riviera`, `dune`, `coast`). `reference/NOTES.md` records what was measured from them.
- `samples/` holds ordinary phone photos to run through the pipeline.

## How it works

Processing is in linear light on 16-bit float render targets, in this order:

1. Decode JPEG, PNG or HEIC with EXIF rotation applied, sRGB to linear.
2. Soften: a light blur sized to the frame, to take the edge off phone sharpening.
3. Lamp light: in a dim room lit by warm lamps, half of the orange cast is taken out before the film sees the photo. See "Lamp light" below.
4. Lens falloff: the corners of the frame get a little less light than the middle (a third to half a stop, `vignette` in a look), the way a real lens does it. It is applied to the light before the film sees it, so it darkens corners without greying them.
5. Exposure, then a film tone curve with a soft shoulder and a tinted black floor. The shoulder mostly works on the strongest channel and keeps the others in proportion, so a pale sky keeps its colour instead of fading to white (`keep` in a look).
6. Colour: white balance, per-hue shifts in OKLCh (eight hue bands), density-style saturation, split toning. A band that mutes a colour mutes it where it is strong and leaves pale colour alone.
7. Halation: the light sources in the photo as shot (lamps, the sun, glints, anything the camera clipped) are blurred wide, tinted red-orange, and only the spill past their edges is added back. A sky the film has merely brightened does not glow.
8. Bloom: a small share of the light (about a tenth) is spread a short way, 0.4% of the frame, as it does inside an emulsion. It is kept light on purpose: the film scans the looks are tuned to are sharp, with fine grain, and more bloom or grain than this reads as an effect.
9. Grain: procedural, sized relative to frame width, mostly luminance, strongest in midtones.
10. Encode to sRGB, optional 3:2 crop.

### Lamp light

Film looks are tuned on daylight. Indoors under warm lamps a phone leaves the scene orange, and a film look on top makes walls and skin more orange still. So before the film, the app estimates the colour of the light from the bright, nearly colourless parts of the photo (walls, ceilings, paper) and removes half of it. Half, because a room lit by lamps should still look warm.

It only acts when three things are true: the scene was dim (read from the photo's exposure data, so photos without it are left alone), the cast is lamp-coloured (yellow to orange), and at least 5% of the photo is bright and nearly colourless. Daylight photos, sunsets, and photos full of one strong colour are not touched.

The preview renders at screen resolution. Export re-decodes the original and renders it in tiles of at most 2048×1024, so a 48MP photo comes out at its original size. Where the browser can't hold a canvas that large (iOS), a built-in streaming JPEG encoder takes over.

The preview caches each stage, so a slider only redoes the work it affects. On a slow GPU it also drops resolution while a slider is moving and sharpens on release.

The pipeline also accepts scene-linear float input (`FilmPipeline.setPreviewSourceLinear`), which is the hook for a RAW/DNG decoder later.

Code map:

- `src/film/looks.ts`: every constant for every look, including the three that only the iPhone app offers so far. This is the file to edit when tuning.
- `src/film/balance.ts`: the lamp light estimate, and the small EXIF reader that tells a dim room from daylight.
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
| `node scripts/exp.cjs <look> '<json>' <out dir> <photo> [more]` | Renders photos with a look and a patch of its constants, without editing `looks.ts`. For trying numbers quickly. |
| `python3 scripts/sync-looks.py` | Copies every film's constants from `src/film/looks.ts` into `ios/Engine/Look.swift`. Run it after tuning. |
| `npm run grid` | Builds a comparison sheet per look in `out/grid/`: film scans, app output, phone originals. Run `tune` first. |
| `node scripts/check-roundtrip.cjs <photo>` | Pass-through export. Fails if the output size differs from the input. Add `--encoder` to force the streaming encoder, `--maxtex=1024` to force small tiles. |
| `node scripts/check-stages.cjs <photo>` | Switches each stage off in turn and reports how much the picture changes. |
| `node scripts/check-ui.cjs <photo> [more]` | Checks that every control is within thumb reach with a 44px touch target, and that a slider move reaches the screen in under 100 ms. Give several photos to check the batch layout. |
| `node scripts/check-batch.cjs <photo> <photo> [more]` | Loads a batch, exports it, and checks that each file is full size and identical to exporting that photo alone, that the ZIP unzips, and that switching, removing and the sample photo work. |
| `node scripts/make-demo.cjs [look]` | Rebuilds the film half of the landing screen's before/after. |

The tuning loop: edit `src/film/looks.ts`, run `tune` and `grid`, compare the middle row of each sheet with the top row. `tune` takes `--balance auto|dim|off`: `auto` reads each photo's exposure data, `dim` treats every photo as a dim room, `off` skips the lamp light step.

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

## The iPhone app

`ios/` holds a native iPhone app with eight films and nothing to set. No sliders, no settings screen.

| Film | Character |
|---|---|
| Moss, Lagoon, Ochre, Salt | The four looks above, tuned against film scans. |
| Acacia | Bright safari film. Light sky that leans cyan, vivid yellow-green grass, red earth, grain you can see. Tuned against ten safari film scans. |
| Linen | Soft and gentle, for people. Low contrast, open shadows, light skin, quiet greens. |
| Ember | Night film. Cool blue-green shadows, warm lights with a red glow, coarse grain. |
| Graphite | Black and white. Darker sky, brighter skin, heavy grain. |

Linen, Ember and Graphite were tuned by eye on a handful of test photos, with no film scans behind them, so treat them as first drafts. Acacia has scans behind it, but no phone photos of the same scenes, so it was matched on stand-in photos and is a first draft too. The web picker still shows only the first four.

**Camera.** The app opens on the camera, and the viewfinder already shows the film look, so what you see is what you get. The film names sit on a strip under the viewfinder, and the one in the middle is loaded. Slide the strip, tap a name, or swipe sideways across the viewfinder to load a different film. Drag up or down to brighten or darken, tap to focus, tap a lens pill to change lens. The shutter also works from the volume buttons and Camera Control.

The frame is 3:2, the shape of a 35mm negative. The sensor is 4:3, so a strip is trimmed from each end of its short side, and the viewfinder shows exactly what is kept.

Each shot is saved to Apple Photos as one photo with two layers: the film version you see, and a plain version underneath. "Revert" in the Photos app brings the plain one back at any time. Saving a new shot this way needs no confirmation.

**Developed from the sensor, not from the phone's photo.** This is the biggest single thing behind the film look. A finished iPhone photo has already been through Apple's processing: shadows lifted, highlights pulled down region by region, edges sharpened, textures crisped. That is where the "phone look" comes from, and no film look laid on top can take it back out. So on phones that support Apple ProRAW (the Pro models), each shot also captures the sensor's own data, and the app makes its own plain picture from it:

1. Decode the raw file to linear light with Apple's sharpening, contrast and most of its local tone mapping turned off.
2. Set the exposure from the phone's own photo of the same shot, measured on a coarse grid. The phone's metering is good; it is only its rendering that we don't want. The match is made on the midtones, where the subject usually is, so a sky the phone has darkened doesn't drag the subject down with it. That is exposing for the subject and letting the highlights fall where they fall, which is how negative film is shot.
3. Set black and white for the frame, the way a lab scanner does for each negative: take off the haze level, and if nothing in the frame comes near white, stretch the brighter half toward it (within limits, so fog stays fog).
4. One highlight shoulder for the whole frame, as long as the frame needs. A sky several times brighter than white is eased in under white with its clouds intact, instead of being flattened area by area.

That plain picture is what the film is developed from, and it is also what is saved as the original underneath, so developing the same shot again later in a different film starts from the same place.

The raw route is checked on every shot. If the phone has no ProRAW, the raw file doesn't arrive, it won't decode, or its picture doesn't line up with the phone's photo, the app quietly uses the phone's photo instead. After two misses in a row it stops asking for raw until the app is restarted or the camera is flipped. A small RAW mark in the corner of the viewfinder shows while shots are being made this way, and goes when they aren't. Each saved photo carries a short note in its EXIF comment saying which route it took and how long the scan took.

The films soften a picture slightly to take the edge off phone sharpening. A scan was never sharpened, so it gets less of that (0.4 of it). The scan's file is marked as one in its metadata, so the lab does the same when it develops that shot again.

**Your photos.** The thumbnail beside the shutter opens the photo you just took. Done goes back to the camera, and All photos goes on to a contact sheet of your library, grouped by day. Before the first shot, the button opens the contact sheet directly. Nothing is ticked until you tick it: one photo at a time, or a whole day with Tick all, which skips photos that are already developed. Pick a film, tap Develop, and the ticked photos are developed in place, again with the original kept underneath. Photos asks once per batch before it lets an app change existing photos. That prompt belongs to iOS and can't be removed. Undo puts the whole batch back.

Tap any photo to see it large. Swipe between photos, try each film, hold to see the original, then develop that one photo or send it back to its original.

### Run it on your iPhone

Needs a Mac with Xcode 16 or newer and an iPhone on iOS 17 or newer.

1. Open `ios/Negative.xcodeproj` in Xcode.
2. Select the Negative target, open Signing & Capabilities, and pick your team. If Xcode says the bundle identifier is taken, change `com.sathcommits.negative` to one of your own.
3. Plug in the phone, choose it as the run destination, and press Run.

The simulator has no camera. There the app uses the newest library photo as a stand-in for the sensor, which is enough to click through every screen.

### How it's built

The film maths is the web pipeline ported to Core Image with four Metal kernels, working in linear light at 16-bit float.

- `ios/Engine/Look.swift`: the constants for the eight films. They are written from `src/film/looks.ts` by `python3 scripts/sync-looks.py`, so tune on the web and run that.
- `ios/Engine/FilmKernels.metal`: lens falloff, tone curve, OKLCh hue bands, split toning, halation, bloom and grain, plus the plain render for raw files.
- `ios/Engine/FilmEngine.swift`: stage order, the halation and bloom maps, JPEG and HEIC output.
- `ios/Engine/Scan.swift`: turns a raw file into a plain picture. The decode settings, the per-frame plan (exposure, black, contrast, shoulder) worked out against the phone's photo, and the checks that decide whether the result can be trusted. Its constants are in `Scan.Settings`.
- `ios/Engine/Frame.swift`: the 3:2 film frame.
- `ios/Engine/Balance.swift`: the lamp light estimate. The camera measures it once per shot, the viewfinder every few frames, the library once per photo.
- `ios/Negative/Camera.swift`, `FilmFeed.swift`, `CameraView.swift`: capture, the live film viewfinder, the camera screen.
- `ios/Negative/Lab.swift`, `LabView.swift`, `PhotoViewer.swift`, `Developer.swift`: the library, batch develop, undo, the single-photo viewer, and writing edits back to Photos.

`ios/NegativeTests` renders the stock demo photo in each look and compares it with what the web app produces for the same photo (`ref-<look>.jpg`). `ScanTests.swift` covers the raw route: the exposure match, the trust check, the per-frame levels, the highlight curve, the 3:2 trim, and a run over real raw files when the `NEG_RAW` folder holds any. If you retune a look, rebuild those references: run `node scripts/tune.cjs --in public/demo --only before --edge 1600`, then shrink each result to 400 pixels wide and save it over the matching file.

`scripts/rawlab/scan.py` is a stand-in for the raw scan that runs on any computer: give it Apple ProRAW files and it writes the phone's picture and the app's scan side by side, ready for `scripts/tune.cjs`. It is how the scan's numbers were tuned, and they are written in both places, so change `Scan.Settings` and the script together.

`.github/workflows/ios.yml` builds the app and runs the tests on a macOS runner. It downloads one public-domain iPhone raw file from raw.pixls.us for the raw test (the test is skipped if the download fails). It also compiles the app for a real iPhone, unsigned, because the camera code is left out of simulator builds. It runs only when someone starts it by hand from the Actions tab. It does not release anything.

### Get it on your phone without a Mac (TestFlight)

`.github/workflows/ios-testflight.yml` builds the app on a macOS runner, signs it, and uploads it to TestFlight. It also runs only when started by hand: Actions tab, "iOS TestFlight", "Run workflow". A run takes roughly 10 to 15 minutes, and Apple then takes 5 to 15 more to process the build before it appears in the TestFlight app.

It signs with Apple's cloud-managed certificate through an App Store Connect API key, so there is no certificate to create or store. One-time setup, all of it in a browser:

1. **Register the app's ID.** developer.apple.com/account, then Certificates, IDs & Profiles, Identifiers, "+". Choose App IDs, then App. Description: Negative. Bundle ID: Explicit, `com.sathcommits.negative`.
2. **Create the app record.** appstoreconnect.apple.com, Apps, "+", New App. Platform iOS, pick the bundle ID from step 1, any SKU. The name has to be unique on the App Store, so plain "Negative" will likely be taken. Pick anything for now; it can change later, and the name under the icon stays "Negative".
3. **Create an API key.** App Store Connect, Users and Access, Integrations, App Store Connect API, Team Keys, "+". Access: Admin (cloud signing needs it). Note the Issuer ID at the top of the page and the new key's Key ID, and download the `.p8` file. It can be downloaded only once.
4. **Find your Team ID.** developer.apple.com/account, Membership details.
5. **Add four secrets to this repo.** Settings, Secrets and variables, Actions, New repository secret:

   | Secret | Value |
   |---|---|
   | `ASC_KEY_ID` | The Key ID from step 3 |
   | `ASC_ISSUER_ID` | The Issuer ID from step 3 |
   | `ASC_KEY_P8` | The whole text of the `.p8` file, including the BEGIN and END lines |
   | `APPLE_TEAM_ID` | The Team ID from step 4 |

6. **Run the workflow.** If secrets are missing it still builds the app, then stops and names the ones it needs.
7. **After the first upload,** in App Store Connect open the app, TestFlight, Internal Testing, create a group and add yourself. Install the TestFlight app on the phone. Later builds reach that group on their own.

Each run uses the current time as the build number, so builds never clash. The workflow log is public because the repo is; signing identities are masked in it. This workflow has not been run yet, so the first run is its test.

### What has and hasn't been tested

Checked on a GitHub macOS runner (Xcode 26.6, iPhone 17 Pro simulator, iOS 26.5):

- The project builds, for the simulator and (unsigned) for a real iPhone. The second matters because the capture code is left out of simulator builds.
- Each of the eight films, rendered natively, matches the web app's render of the same photo: 1.5 to 1.9 levels out of 255 on average, and no region of the picture more than 4.6 levels off. This covers the reworked films, the colour-keeping highlight curve, lens falloff, halation from light sources only, and bloom.
- Lamp light: a warm lamp cast in a dim room is half corrected, daylight and photos with no exposure data are left alone, only lamp-coloured casts are touched, and the correction changes the developed photo.
- The sliding film strip and the scrolling film row, seen in the simulator screenshots: the loaded film sits in the middle, and tapping a name moves the strip.
- The raw route, on one real iPhone 12 Pro raw file read by Apple's own decoder in the simulator: the file's sideways preview is turned upright, the scan is trusted as the same scene as the phone's picture (likeness 0.93), it comes out within 7% of the phone's overall brightness, it is trimmed to 3:2, written as HEIC, and developed. The same run saved the scan and the films made from it, which were looked at next to the phone's picture.
- The raw route's sums on made-up scenes: exposure follows the subject when the phone has darkened the sky, a different scene or a blank decode is not trusted, a hazy frame is stretched and a bright sky gets a long shoulder, and the highlight curve never clips or turns back.
- A scan's file carries its mark through being written and read back, which is how the lab knows to soften it less.
- The 3:2 viewfinder, seen in the simulator screenshots.
- Frame size survives, strength zero gives back the original, grain changes with its seed, and a saved recipe reads back the same.
- The journey runs in the simulator with a stand-in for the sensor: allow access, switch films, take a shot, open Your photos, develop four photos in Salt, open one in the viewer, preview it in another film, then undo the batch.

Not tested:

- Sliding the strip with a finger. The simulator run only tapped names.
- Lamp light on a real phone: whether the viewfinder eases into the correction smoothly, and how it looks on real lamp-lit rooms beyond the one test photo.
- Anything on a real iPhone. That covers the camera itself, the live film viewfinder (speed, orientation, how it looks on the front camera), lens switching, focus and exposure, location tags, and the volume and Camera Control shutter.
- The Photos confirmation when developing or reverting existing photos. The simulator did both without asking; a phone is expected to ask once per batch.
- Developing a single photo from the viewer, and its Back to original button.
- Raw capture on a real phone. The simulator has no camera, so whether the phone delivers the raw file alongside the photo, how long a shot takes to develop, and how the result looks next to the phone's own photo are all still to be seen on a device. The fallbacks mean a failure here should cost quality, not photos.
- Raw files from an iPhone 17 or 18 Pro. The scan's numbers were tuned on twelve raw files from iPhone 12 Pro to 16 Pro Max, in a stand-in for Apple's decoder that agreed with the real one to about 1% on the one file both were run on. Newer phones store raw files differently, and none could be found to test with.
- The scan on people under warm lamps. The sample files had one indoor face and one lit sports hall, both of which came out well, but no lamp-lit room.
- HEIC, Live Photo and 48MP inputs in the library. The test photos were 1600 pixel JPEGs.
- Large batches, and memory use while developing them.

## Three tuning changes to try next

1. **Lift backlit faces.** People standing against a bright sky stay dark in every look, because film contrast deepens what the phone already underexposed. A gentle lift in the lower midtones only (raise the tone curve between the black floor and the pivot, leave the floor itself alone) would help skin without flattening the picture. Start in `toneCurve` in `shaders.ts` and expose the amount per look.

2. **Protect skin in Lagoon, and make Ochre's warmth relative.** Lagoon's saturation and density push skin toward orange. Narrowing the orange band or lowering its chroma while keeping blue and green strong should hold the look on landscapes and calm it on people. Ochre adds a fixed warm balance, which is too much on photos that are already warm (indoor tungsten light). Scaling its white balance by how warm the input's midtones already are would even that out.

3. **Measure grain for Ochre and Salt from real frames.** Their reference images are collages of small tiles, so grain size and strength could not be measured and were scaled down from Moss. One full-resolution scan from each set would be enough to set `grain.amount`, `grain.cells` and the shadow and highlight falloff properly. The same scans would settle whether halation should stay on by default, since none of the current references shows it clearly.
