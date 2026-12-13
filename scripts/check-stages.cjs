// Step 2 check: each pipeline stage can be switched off on its own, and doing
// so changes the picture. Prints the mean per-pixel difference (0..255) between
// the full pipeline and the pipeline with one stage disabled.
// Usage: node scripts/check-stages.cjs <photo> [look]
const path = require('node:path');
const { startServer, openApp, loadPhoto, exportTo, ROOT } = require('./lib.cjs');

const STAGES = ['soften', 'tone', 'color', 'halation', 'grain'];

(async () => {
  const file = path.resolve(process.argv[2]);
  const look = process.argv[3] || 'alpine';
  const server = await startServer();
  const { browser, page } = await openApp(server.url, { query: 'debug' });
  let failed = false;
  try {
    await loadPhoto(page, file);
    await page.evaluate((l) => window.__film.setLook(l), look);
    const dir = path.join(ROOT, 'out', 'stages');
    const all = Object.fromEntries(STAGES.map((s) => [s, true]));

    // Mean absolute difference between two exports, measured in the page.
    const diff = (a, b) =>
      page.evaluate(
        async ([sa, sb]) => {
          const px = async (stages) => {
            window.__film.setStages(stages);
            const r = await window.__film.export({ maxEdge: 1400 });
            const bmp = await createImageBitmap(r.blob);
            const c = new OffscreenCanvas(bmp.width, bmp.height);
            const ctx = c.getContext('2d');
            ctx.drawImage(bmp, 0, 0);
            return ctx.getImageData(0, 0, bmp.width, bmp.height).data;
          };
          const A = await px(sa);
          const B = await px(sb);
          let sum = 0;
          for (let i = 0; i < A.length; i += 4) sum += Math.abs(A[i] - B[i]) + Math.abs(A[i + 1] - B[i + 1]) + Math.abs(A[i + 2] - B[i + 2]);
          return sum / ((A.length / 4) * 3);
        },
        [a, b],
      );

    const noise = await diff(all, all);
    console.log(`same settings twice (noise floor): ${noise.toFixed(3)}`);
    for (const s of STAGES) {
      const d = await diff(all, { ...all, [s]: false });
      const ok = d > noise + 0.05;
      if (!ok) failed = true;
      console.log(`${s.padEnd(9)} off -> mean diff ${d.toFixed(2)} ${ok ? 'ok' : 'NO VISIBLE CHANGE'}`);
      await page.evaluate((st) => window.__film.setStages(st), { ...all, [s]: false });
      await exportTo(page, path.join(dir, `${look}-no-${s}.jpg`), { maxEdge: 1400 });
    }
    await page.evaluate((st) => window.__film.setStages(st), all);
    await exportTo(page, path.join(dir, `${look}-all.jpg`), { maxEdge: 1400 });
    await page.evaluate((st) => window.__film.setStages(st), Object.fromEntries(STAGES.map((s) => [s, false])));
    await exportTo(page, path.join(dir, `${look}-none.jpg`), { maxEdge: 1400 });
    await page.evaluate((st) => window.__film.setStages(st), all);
    await page.screenshot({ path: path.join(dir, 'ui.png') });
  } finally {
    await browser.close();
    server.stop();
  }
  process.exit(failed ? 1 : 0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
