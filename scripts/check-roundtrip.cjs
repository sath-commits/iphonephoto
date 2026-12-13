// Step 1 check: a photo goes in, the same number of pixels comes out.
// Usage: node scripts/check-roundtrip.cjs <photo> [--encoder] [--maxtex=N]
const path = require('node:path');
const { startServer, openApp, loadPhoto, exportTo, ROOT } = require('./lib.cjs');

(async () => {
  const file = path.resolve(process.argv[2]);
  const forceEncoder = process.argv.includes('--encoder');
  const mt = process.argv.find((a) => a.startsWith('--maxtex='));
  const server = await startServer();
  const { browser, page } = await openApp(server.url, { query: 'stages=' }); // every stage off: pass-through
  try {
    const gpu = await page.evaluate(() => {
      const p = window.__film.pipeline;
      const dbg = p.gl.getExtension('WEBGL_debug_renderer_info');
      return { float: p.floatTargets, maxTex: p.maxTextureSize, renderer: dbg ? p.gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) : '?' };
    });
    console.log('gpu', gpu);
    const t0 = Date.now();
    await loadPhoto(page, file);
    const src = await page.evaluate(() => ({ w: window.__film.state.fullW, h: window.__film.state.fullH, cw: document.getElementById('view').width, ch: document.getElementById('view').height }));
    console.log('loaded', src, `${Date.now() - t0} ms`);
    const tag = (forceEncoder ? 'encoder' : 'canvas') + (mt ? '-' + mt.slice(9) : '');
    const out = path.join(ROOT, 'out', 'roundtrip', `${path.basename(file, path.extname(file))}-${tag}.jpg`);
    const info = await exportTo(page, out, { forceEncoder, maxTextureSize: mt ? Number(mt.slice(9)) : undefined });
    console.log('exported', info, '->', path.relative(ROOT, out));
    if (info.width !== src.w || info.height !== src.h) throw new Error('dimension mismatch');
  } finally {
    await browser.close();
    server.stop();
  }
  process.exit(0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
