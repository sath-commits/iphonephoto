// Shared helpers for the Playwright scripts: start Vite, open the app in a
// phone-sized viewport, push a photo through it, and pull the JPEG back out.
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require('playwright');

const ROOT = path.resolve(__dirname, '..');
const PORT = Number(process.env.PORT || 5199);

async function startServer() {
  if (process.env.APP_URL) return { url: process.env.APP_URL, stop: () => {} };
  // Run Vite's entry directly so that stop() kills the server itself, not a wrapper.
  const bin = path.join(ROOT, 'node_modules', 'vite', 'bin', 'vite.js');
  const proc = spawn(process.execPath, [bin, '--port', String(PORT), '--strictPort'], { cwd: ROOT, stdio: 'ignore' });
  const url = `http://localhost:${PORT}/`;
  for (let i = 0; i < 80; i++) {
    try {
      const res = await fetch(url);
      if (res.ok) return { url, stop: () => proc.kill() };
    } catch {}
    await new Promise((r) => setTimeout(r, 250));
  }
  proc.kill();
  throw new Error('Vite did not start');
}

// iPhone-sized viewport. Chromium, not Safari: layout and the pipeline are
// covered, WebKit-specific behaviour is not.
async function openApp(url, { query = '', viewport = { width: 390, height: 844 }, dpr = 3 } = {}) {
  const browser = await chromium.launch({
    args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'],
  });
  const context = await browser.newContext({
    viewport,
    deviceScaleFactor: dpr,
    isMobile: true,
    hasTouch: true,
  });
  const page = await context.newPage();
  page.on('pageerror', (e) => console.error('[pageerror]', e.message));
  page.on('console', (m) => {
    if (m.type() === 'error') console.error('[console]', m.text());
  });
  await page.goto(url + (query ? '?' + query : ''));
  await page.waitForFunction(() => !!window.__film);
  return { browser, page };
}

// Opens one photo (or several, given an array) in place of whatever was open before.
async function loadPhoto(page, file) {
  await page.evaluate(() => window.__film.clear());
  await page.setInputFiles('#file', file);
  await page.waitForFunction(() => window.__film.state.fullW > 0 && document.getElementById('busy').hidden, null, {
    timeout: 180000,
  });
}

// Run a full export in the page and write the JPEG to disk. Returns export metadata.
async function exportTo(page, outFile, opts = {}) {
  const info = await page.evaluate(async (o) => {
    const t0 = performance.now();
    const r = await window.__film.export(o);
    window.__blob = r.blob;
    return { width: r.width, height: r.height, tiles: r.tiles, path: r.path, bytes: r.blob.size, ms: Math.round(performance.now() - t0) };
  }, opts);
  const CH = 3 * 1024 * 1024;
  const parts = [];
  for (let off = 0; off < info.bytes; off += CH) {
    const b64 = await page.evaluate(
      async ([a, b]) => {
        const buf = new Uint8Array(await window.__blob.slice(a, b).arrayBuffer());
        let s = '';
        for (let i = 0; i < buf.length; i += 0x8000) s += String.fromCharCode.apply(null, buf.subarray(i, i + 0x8000));
        return btoa(s);
      },
      [off, Math.min(info.bytes, off + CH)],
    );
    parts.push(Buffer.from(b64, 'base64'));
  }
  fs.mkdirSync(path.dirname(outFile), { recursive: true });
  fs.writeFileSync(outFile, Buffer.concat(parts));
  return info;
}

function listImages(dir) {
  if (!fs.existsSync(dir)) return [];
  return fs
    .readdirSync(dir)
    .filter((f) => /\.(jpe?g|png|heic|heif)$/i.test(f))
    .sort()
    .map((f) => path.join(dir, f));
}

module.exports = { ROOT, startServer, openApp, loadPhoto, exportTo, listImages };
