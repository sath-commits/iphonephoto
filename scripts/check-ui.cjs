// Step 4 check, on an iPhone-sized viewport (390x844):
//  1. every control sits in the lower part of the screen, inside the viewport, with a
//     touch target of at least 44px, so one thumb reaches it without scrolling
//  2. moving a slider puts a new frame on screen in under 100 ms
// Usage: node scripts/check-ui.cjs <photo> [more photos]
// Runs in headless Chromium on a software GPU, so timings are a pessimistic stand-in for a phone.
const path = require('node:path');
const fs = require('node:fs');
const { startServer, openApp, loadPhoto, ROOT } = require('./lib.cjs');

const VIEW = { width: 390, height: 844 };
// Holding a phone one-handed, the thumb comfortably covers roughly the lower 60% of the screen.
const THUMB_TOP = VIEW.height * 0.4;

(async () => {
  const files = process.argv.slice(2).map((f) => path.resolve(f));
  const server = await startServer();
  const { browser, page } = await openApp(server.url, { viewport: VIEW });
  let failed = false;
  try {
    await loadPhoto(page, files);
    const dir = path.join(ROOT, 'out', 'ui');
    fs.mkdirSync(dir, { recursive: true });
    await page.screenshot({ path: path.join(dir, 'phone.png') });

    const controls = await page.evaluate(() => {
      const out = [];
      const add = (name, el) => {
        const r = el.getBoundingClientRect();
        out.push({ name, top: Math.round(r.top), bottom: Math.round(r.bottom), left: Math.round(r.left), right: Math.round(r.right), h: Math.round(r.height), w: Math.round(r.width) });
      };
      document.querySelectorAll('#looks .look').forEach((b) => add('look ' + b.textContent, b));
      // On a phone one slider shows at a time, chosen from the row of tools.
      document.querySelectorAll('#tools .tool').forEach((b) => add('tool ' + b.querySelector('.tool-name').textContent, b));
      add('slider (active)', document.querySelector('#sliders .slider.active'));
      document.querySelectorAll('#strip .thumb-pick').forEach((b, i) => add('photo ' + (i + 1), b));
      add('Add photos', document.getElementById('add'));
      add('3:2 crop', document.querySelector('.toggle'));
      const one = document.getElementById('export-one');
      if (!one.hidden) add('This one', one);
      add('Export', document.getElementById('export'));
      const canvas = document.getElementById('view').getBoundingClientRect();
      return { out, scrolls: document.documentElement.scrollHeight > innerHeight + 1, canvas: { w: Math.round(canvas.width), h: Math.round(canvas.height) } };
    });
    console.log(`preview on screen: ${controls.canvas.w}x${controls.canvas.h} css px, page scrolls: ${controls.scrolls}`);
    for (const c of controls.out) {
      const inView = c.top >= 0 && c.bottom <= VIEW.height && c.left >= 0 && c.right <= VIEW.width;
      const ok = inView && c.top >= THUMB_TOP && c.h >= 44;
      if (!ok) failed = true;
      console.log(`${ok ? 'ok  ' : 'FAIL'} ${c.name.padEnd(18)} y ${c.top}-${c.bottom}  ${c.w}x${c.h}`);
    }
    if (controls.scrolls) failed = true;

    // Slider latency: from the input event to the frame being fully drawn.
    const timings = await page.evaluate(async () => {
      const gl = window.__film.pipeline.gl;
      const px = new Uint8Array(4);
      const res = {};
      for (const input of document.querySelectorAll('#sliders input')) {
        document.querySelector(`.tool[aria-controls="row-${input.id.slice(2)}"]`).click();
        const min = Number(input.min), max = Number(input.max);
        const t = [];
        for (let i = 0; i < 16; i++) {
          input.value = String(Math.round(min + ((max - min) * ((i * 7) % 16)) / 15));
          const t0 = performance.now();
          input.dispatchEvent(new Event('input', { bubbles: true }));
          await new Promise((r) => requestAnimationFrame(r)); // the app renders in this frame
          gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px); // wait for the GPU to finish
          t.push(performance.now() - t0);
        }
        t.sort((a, b) => a - b);
        res[input.id.slice(2)] = { median: t[8], max: t[15] };
      }
      return res;
    });
    for (const [k, v] of Object.entries(timings)) {
      const ok = v.max < 100;
      if (!ok) failed = true;
      console.log(`${ok ? 'ok  ' : 'FAIL'} ${k.padEnd(10)} median ${v.median.toFixed(1)} ms, worst ${v.max.toFixed(1)} ms`);
    }
  } finally {
    await browser.close();
    server.stop();
  }
  process.exit(failed ? 1 : 0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
