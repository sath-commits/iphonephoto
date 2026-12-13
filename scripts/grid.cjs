// Builds the side-by-side comparison sheet for each look:
// reference scans on top, pipeline outputs in the middle, phone originals below.
// Run `npm run tune` first so out/tune/<look>/ has outputs.
//   node scripts/grid.cjs [--in samples] [--look alpine,riviera]
const fs = require('fs');
const path = require('path');
const { chromium } = require('playwright');
const { listImages } = require('./lib.cjs');

const root = path.resolve(__dirname, '..');
const arg = (name, fallback) => {
  const i = process.argv.indexOf('--' + name);
  return i > 0 ? process.argv[i + 1] : fallback;
};
const inDir = path.resolve(root, arg('in', 'samples'));
const looks = arg('look', 'alpine,riviera,dune,coast').split(',');
const url = (f) => 'file://' + f.split(path.sep).map(encodeURIComponent).join('/');

(async () => {
  const originals = listImages(inDir);
  if (!originals.length) throw new Error(`No photos in ${inDir}`);
  const outDir = path.join(root, 'out', 'grid');
  fs.mkdirSync(outDir, { recursive: true });
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 2200, height: 900 } });
  for (const look of looks) {
    const refs = listImages(path.join(root, 'reference', look));
    const outs = originals
      .map((f) => path.join(root, 'out', 'tune', look, path.basename(f).replace(/\.[^.]+$/, '.jpg')))
      .filter((f) => fs.existsSync(f));
    const row = (label, files, h) =>
      `<h2>${label}</h2><div class="row" style="height:${h}px">${files
        .map((f) => `<img src="${url(f)}">`)
        .join('')}</div>`;
    const html = `<!doctype html><meta charset="utf-8"><style>
      body{margin:0;padding:20px 24px 28px;background:#131110;color:#ece4d6;font:15px/1.3 -apple-system,Helvetica,Arial,sans-serif;width:max-content;min-width:2150px}
      h1{font-size:26px;margin:0 0 4px;text-transform:capitalize} h2{font-size:13px;font-weight:500;letter-spacing:.08em;text-transform:uppercase;opacity:.65;margin:18px 0 8px}
      .row{display:flex;gap:8px} .row img{height:100%;width:auto;display:block}
    </style><h1>${look}</h1>
    ${row('Reference film scans', refs, 300)}
    ${row('This app, default settings', outs, 300)}
    ${row('Phone originals', originals, 300)}`;
    const htmlFile = path.join(outDir, `${look}.html`);
    fs.writeFileSync(htmlFile, html);
    await page.goto(url(htmlFile));
    await page.waitForFunction(() => [...document.images].every((i) => i.complete && i.naturalWidth > 0));
    const file = path.join(outDir, `${look}.jpg`);
    await page.screenshot({ path: file, fullPage: true, type: 'jpeg', quality: 88 });
    console.log('wrote', path.relative(root, file));
  }
  await browser.close();
  process.exit(0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
