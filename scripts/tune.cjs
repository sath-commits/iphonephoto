// Step 3 harness: run every photo in a folder through the pipeline and save
// the results, so they can be compared with the reference scans.
//
//   node scripts/tune.cjs [--in samples] [--look alpine,riviera] [--only name] [--edge 2048] [--crop] [--balance auto|dim|off]
//
// --balance dim treats every photo as shot in a dim room, for photos whose exposure data is gone.
//
// Output goes to out/tune/<look>/<photo>.jpg plus a phone-screen screenshot.
const path = require('node:path');
const fs = require('node:fs');
const { startServer, openApp, loadPhoto, exportTo, listImages, ROOT } = require('./lib.cjs');

function arg(name, fallback) {
  const i = process.argv.indexOf('--' + name);
  return i >= 0 && process.argv[i + 1] && !process.argv[i + 1].startsWith('--') ? process.argv[i + 1] : fallback;
}

(async () => {
  const inDir = path.resolve(ROOT, arg('in', 'samples'));
  const only = arg('only', '');
  const edge = Number(arg('edge', '2048'));
  const crop = process.argv.includes('--crop');
  const files = listImages(inDir).filter((f) => !only || path.basename(f).includes(only));
  if (!files.length) {
    console.error(`No photos in ${path.relative(ROOT, inDir)}. Add JPEG, PNG or HEIC files there first.`);
    process.exit(1);
  }
  const server = await startServer();
  const { browser, page } = await openApp(server.url);
  try {
    await page.evaluate((m) => window.__film.setBalance(m), arg('balance', 'auto'));
    const all = await page.evaluate(() => window.__film.looks.map((l) => l.id));
    const looks = arg('look', all.join(',')).split(',');
    for (const file of files) {
      const name = path.basename(file, path.extname(file));
      await loadPhoto(page, file);
      await page.evaluate((c) => window.__film.setCrop(c), crop);
      for (const look of looks) {
        await page.evaluate((l) => window.__film.setLook(l), look);
        const out = path.join(ROOT, 'out', 'tune', look, name + '.jpg');
        const info = await exportTo(page, out, { maxEdge: edge });
        // What the phone screen shows at fit-to-screen size, at device pixels.
        fs.mkdirSync(path.join(ROOT, 'out', 'tune', look, 'screen'), { recursive: true });
        await page.locator('#view').screenshot({ path: path.join(ROOT, 'out', 'tune', look, 'screen', name + '.png') });
        const bal = await page.evaluate(() => window.__film.state.balance.map((v) => v.toFixed(3)).join(' '));
        console.log(`${look.padEnd(8)} ${name}  ${info.width}x${info.height}  ${info.ms} ms  balance ${bal}`);
      }
    }
  } finally {
    await browser.close();
    server.stop();
  }
  process.exit(0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
