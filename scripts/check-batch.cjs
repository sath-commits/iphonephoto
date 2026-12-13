// Batch check, on an iPhone-sized viewport:
//  1. several photos load, the strip shows them, tapping one switches to it
//  2. "Export all" produces one JPEG per photo at that photo's full size, and each one is
//     pixel-for-pixel what exporting that photo on its own gives (the halation map is built
//     from the photo on screen, so a batch that didn't switch photos would fail this)
//  3. the download is a ZIP that unzips cleanly
//  4. removing a photo and the sample photo both work
// Usage: node scripts/check-batch.cjs <photo> <photo> [more photos]
const path = require('node:path');
const fs = require('node:fs');
const { execFileSync } = require('node:child_process');
const { startServer, openApp, loadPhoto, ROOT } = require('./lib.cjs');

(async () => {
  const files = process.argv.slice(2).map((f) => path.resolve(f));
  if (files.length < 2) throw new Error('Give at least two photos.');
  const server = await startServer();
  const { browser, page } = await openApp(server.url);
  let failed = false;
  const check = (ok, text) => {
    if (!ok) failed = true;
    console.log(`${ok ? 'ok  ' : 'FAIL'} ${text}`);
  };
  try {
    // The landing screen and its sample photo.
    check(await page.isVisible('#landing h1'), 'landing explains the app before any photo is added');
    await page.click('#try-sample');
    await page.waitForFunction(() => window.__film.state.fullW > 0 && document.getElementById('busy').hidden);
    check((await page.evaluate(() => window.__film.items.length)) === 1, 'sample photo opens');

    await loadPhoto(page, files);
    await page.waitForFunction(() => window.__film.items.every((i) => i.thumb), null, { timeout: 180000 });
    const n = files.length;
    check((await page.evaluate(() => window.__film.items.length)) === n, `${n} photos loaded, ${n} thumbnails made`);
    check((await page.textContent('#export')) === `Export all ${n}`, `export button reads "Export all ${n}"`);

    await page.click('#strip .thumb:nth-child(2) .thumb-pick');
    await page.waitForFunction(() => window.__film.current === 1 && document.getElementById('busy').hidden);
    check(true, 'tapping the second thumbnail switches to it');

    // Batch export, compared with exporting each photo alone.
    const results = await page.evaluate(async () => {
      const film = window.__film;
      const pixels = async (blob) => {
        const bmp = await createImageBitmap(blob);
        const c = new OffscreenCanvas(256, 256);
        const ctx = c.getContext('2d');
        ctx.drawImage(bmp, 0, 0, 256, 256);
        const out = { w: bmp.width, h: bmp.height, data: ctx.getImageData(0, 0, 256, 256).data };
        bmp.close();
        return out;
      };
      const batch = await film.exportAll();
      const sources = film.items.map((it) => it.file); // load() below replaces the list
      const out = [];
      for (let i = 0; i < batch.length; i++) {
        const src = await createImageBitmap(sources[i], { imageOrientation: 'from-image' });
        const a = await pixels(batch[i]);
        await film.load(sources[i]);
        const alone = await pixels((await film.export()).blob);
        let diff = 0;
        for (let k = 0; k < a.data.length; k++) diff += Math.abs(a.data[k] - alone.data[k]);
        out.push({ name: batch[i].name, w: a.w, h: a.h, srcW: src.width, srcH: src.height, diff: diff / a.data.length });
        src.close();
      }
      return out;
    });
    for (const r of results) {
      check(r.w === r.srcW && r.h === r.srcH, `${r.name}  ${r.w}x${r.h}, same size as the source`);
      check(r.diff < 0.5, `${r.name}  matches a single export of the same photo (mean diff ${r.diff.toFixed(3)})`);
    }
    check(results.length === n && new Set(results.map((r) => r.name)).size === n, 'one uniquely named file per photo');

    // The real button, the real download.
    await loadPhoto(page, files);
    const [dl] = await Promise.all([page.waitForEvent('download', { timeout: 300000 }), page.click('#export')]);
    const dir = path.join(ROOT, 'out', 'batch');
    fs.rmSync(dir, { recursive: true, force: true });
    fs.mkdirSync(dir, { recursive: true });
    const zip = path.join(dir, dl.suggestedFilename());
    await dl.saveAs(zip);
    let listing = '';
    try {
      listing = execFileSync('unzip', ['-o', zip, '-d', dir], { encoding: 'utf8' });
    } catch (e) {
      listing = '';
    }
    const jpgs = fs.readdirSync(dir).filter((f) => f.endsWith('.jpg'));
    check(zip.endsWith('.zip') && jpgs.length === n, `${path.basename(zip)} unzips to ${jpgs.length} JPEGs`);
    check((await page.evaluate(() => document.querySelectorAll('#strip .thumb.done').length)) === n, 'every thumbnail is ticked as exported');

    const [one] = await Promise.all([page.waitForEvent('download', { timeout: 120000 }), page.click('#export-one')]);
    check(one.suggestedFilename().endsWith('.jpg'), `"This one" downloads ${one.suggestedFilename()}`);

    await page.click('#strip .thumb[aria-current="true"] .thumb-x');
    await page.waitForFunction((k) => window.__film.items.length === k && window.__film.current >= 0 && document.getElementById('busy').hidden, n - 1);
    check(true, 'removing a photo leaves the rest and opens the next one');

    await page.screenshot({ path: path.join(dir, 'phone.png') });
  } finally {
    await browser.close();
    server.stop();
  }
  process.exit(failed ? 1 : 0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
