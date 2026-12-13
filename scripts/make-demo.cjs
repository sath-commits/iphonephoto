// Rebuilds the "after" half of the landing screen's before/after from public/demo/before.jpg,
// using the app itself. Run it again whenever the demo look is retuned.
//   node scripts/make-demo.cjs [look]
const path = require('node:path');
const { startServer, openApp, loadPhoto, exportTo, ROOT } = require('./lib.cjs');

(async () => {
  const look = process.argv[2] || 'alpine';
  const server = await startServer();
  const { browser, page } = await openApp(server.url);
  try {
    await loadPhoto(page, path.join(ROOT, 'public', 'demo', 'before.jpg'));
    await page.evaluate((l) => window.__film.setLook(l), look);
    const info = await exportTo(page, path.join(ROOT, 'public', 'demo', 'after.jpg'), { quality: 84 });
    console.log(`after.jpg  ${look}  ${info.width}x${info.height}  ${Math.round(info.bytes / 1024)} KB`);
  } finally {
    await browser.close();
    server.stop();
  }
  process.exit(0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
