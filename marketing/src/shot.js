// usage: node shot.js <html> <out.png> <w> <h> [hash]
const { chromium } = require('playwright');
const path = require('path');
(async () => {
  const [html, out, w, h, hash] = process.argv.slice(2);
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: +w, height: +h }, deviceScaleFactor: 1 });
  await p.goto('file://' + path.resolve(html) + (hash ? '#' + hash : ''));
  await p.evaluate(() => document.fonts.ready);
  await p.waitForTimeout(150);
  await p.screenshot({ path: out, clip: { x: 0, y: 0, width: +w, height: +h } });
  await b.close();
})();
