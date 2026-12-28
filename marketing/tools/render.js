// Renders every store screenshot into marketing/screenshots/.
//   node marketing/tools/render.js            all panels
//   node marketing/tools/render.js iphone-2   just one
const http = require('http');
const fs = require('fs');
const path = require('path');
const { chromium } = require('playwright');

const root = path.resolve(__dirname, '../..');
const out = path.join(root, 'marketing/screenshots');
const types = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.svg': 'image/svg+xml', '.ttf': 'font/ttf' };
const names = ['hero', 'edit-markup', 'tool-grid', 'fill-sign', 'convert', 'organize'];
const watchNames = ['quick-tools', 'send-to-iphone', 'recents', 'qr-code'];
const watchSizes = { 'Watch-49mm-store': '422x514', 'Watch-46mm-store': '416x496', 'Watch-45mm-store': '396x484' };

const jobs = [];
names.forEach((n, i) => {
  jobs.push({ hash: `iphone-${i + 1}`, file: `iPhone-6.9in/0${i + 1}-${n}.png`, w: 1320, h: 2868 });
  jobs.push({ hash: `ipad-${i + 1}`, file: `iPad-13in/0${i + 1}-${n}.png`, w: 2064, h: 2752 });
});
for (const [dir, size] of Object.entries(watchSizes)) {
  const [w, h] = size.split('x').map(Number);
  watchNames.forEach((n, i) => jobs.push({ hash: `watch-${i + 1}-${size}`, file: `${dir}/0${i + 1}-${n}.png`, w, h }));
}

(async () => {
  const server = http.createServer((req, res) => {
    const file = path.join(root, decodeURIComponent(req.url.split('?')[0]));
    if (!file.startsWith(root) || !fs.existsSync(file)) { res.writeHead(404); return res.end(); }
    res.writeHead(200, { 'Content-Type': types[path.extname(file)] || 'application/octet-stream' });
    fs.createReadStream(file).pipe(res);
  }).listen(0);
  const port = server.address().port;
  const only = process.argv.slice(2);
  const browser = await chromium.launch();
  for (const j of jobs) {
    if (only.length && !only.some((o) => j.hash.startsWith(o))) continue;
    const page = await browser.newPage({ viewport: { width: j.w, height: j.h }, deviceScaleFactor: 1 });
    page.on('pageerror', (e) => console.error(j.hash, e.message));
    page.on('console', (m) => m.type() === 'error' && console.error(j.hash, m.text()));
    await page.goto(`http://localhost:${port}/marketing/tools/promo.html#${j.hash}`);
    await page.evaluate(() => window.ready);
    const target = path.join(out, j.file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    await page.screenshot({ path: target, omitBackground: false });
    await page.close();
    console.log(j.file);
  }
  await browser.close();
  server.close();
})();
