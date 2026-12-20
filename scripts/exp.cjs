// Tuning experiments: render photos with a look and a patch of its constants, without a rebuild.
//
//   node scripts/exp.cjs <look> '<json patch>' <out dir> <photo> [photo...] [--edge 1200] [--balance dim]
//
// The patch is merged into the look, so '{"halation":{"amount":0,"threshold":0.6,"radius":0.006,"tint":[1,0.3,0.1]}}'
// replaces the whole halation block. Results go to <out dir>/<photo name>.jpg.
const path = require('node:path');
const { startServer, openApp, loadPhoto, exportTo } = require('./lib.cjs');

(async () => {
  const args = process.argv.slice(2);
  const flag = (name, fallback) => {
    const i = args.indexOf('--' + name);
    if (i < 0) return fallback;
    const v = args[i + 1];
    args.splice(i, 2);
    return v;
  };
  const edge = Number(flag('edge', '1200'));
  const balance = flag('balance', 'auto');
  const [look, patch, outDir, ...photos] = args;
  const server = await startServer();
  const { browser, page } = await openApp(server.url);
  try {
    await page.evaluate((m) => window.__film.setBalance(m), balance);
    for (const file of photos) {
      await loadPhoto(page, path.resolve(file));
      await page.evaluate(
        ([l, p]) => {
          window.__film.setLook(l);
          window.__film.patchLook(p);
        },
        [look, JSON.parse(patch || '{}')],
      );
      const out = path.join(path.resolve(outDir), path.basename(file, path.extname(file)) + '.jpg');
      await exportTo(page, out, { maxEdge: edge });
      console.log(look, path.basename(out));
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
