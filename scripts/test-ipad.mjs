import { webkit, chromium } from 'playwright';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { once } from 'node:events';
import { strict as assert } from 'node:assert';
import { sampleBook } from './fixture.mjs';

const html = await readFile('dist-ipad/index.html');
const server = createServer((req, res) => {
  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
  res.end(html);
}).listen(0, '127.0.0.1');
await once(server, 'listening');
const url = 'http://127.0.0.1:' + server.address().port + '/';
try {
  for (const engine of [chromium, webkit]) {
    const chromiumOptions = process.env.BROWSER_CHANNEL === 'bundled'
      ? {}
      : { channel: process.env.BROWSER_CHANNEL || 'chrome' };
    const browser = await engine.launch(engine === chromium ? chromiumOptions : {});
    try {
      const page = await browser.newPage({ viewport: { width: 768, height: 1024 }, hasTouch: true });
      page.setDefaultTimeout(15000);
      page.setDefaultNavigationTimeout(45000);
      const errors = [];
      page.on('pageerror', error => { errors.push(error.message); console.error(error); });
      page.on('request', request => { if (request.url() !== url) errors.push(request.url()); });
      await page.addInitScript(() => {
        for (const name of ['fetch', 'indexedDB', 'TextDecoder', 'TextEncoder']) {
          Object.defineProperty(window, name, { value: undefined });
        }
      });
      await page.goto(url);
      const tap = selector => page.locator(selector).tap();
      await tap('#books button');
      await page.locator('article span').filter({ hasText: /^dogs/ }).tap();
      if (process.env.TEST_DICTIONARY) {
        const definition = await page.locator('#definition').textContent();
        assert.ok(definition && !definition.includes('未收录'));
      }
      await page.locator('#ratings button').first().tap();
      await page.locator('article .r1').waitFor();
      await tap('#next');
      await page.locator('article').filter({ hasText: 'Evening' }).waitFor();
      await page.reload();
      await tap('#books button');
      await page.locator('article').filter({ hasText: 'Evening' }).waitFor();
      await tap('#prev');
      await page.locator('article .r1').waitFor();
      await tap('#settings');
      await page.locator('#wordbook').fill('words:\n  river: 5');
      await tap('#merge');
      await page.locator('#word-count').filter({ hasText: '2 条' }).waitFor();
      await tap('#done');
      await page.locator('article .r5').waitFor();
      await tap('#back');
      const upload = (name, buffer) => page.locator('#file').setInputFiles({ name, buffer, mimeType: 'application/epub+zip' });
      await upload('broken.epub', Buffer.from('invalid'));
      await page.locator('#message').filter({ hasText: 'DRM' }).waitFor();
      await upload('import.epub', await sampleBook());
      await page.locator('#content span').first().waitFor();
      await tap('#back');
      for (const path of process.argv.slice(2)) {
        await upload('local.epub', await readFile(path));
        await page.locator('#reader').waitFor();
        const chapters = await page.locator('#chapter option').count();
        assert.ok(chapters > 0);
        for (let i = 0; i < Math.min(8, chapters); i++) {
          await page.locator('#chapter').selectOption(String(i));
          await page.waitForFunction(() => document.getElementById('message').textContent === '');
          if (await page.locator('article span').count()) break;
        }
        assert.ok(await page.locator('article span').count());
        console.log('Local EPUB opened with', chapters, 'sections');
        await tap('#back');
      }
      assert.deepEqual(errors, []);
      console.log(engine.name(), 'touch reader, progress, wordbook and import passed');
    } finally { await browser.close(); }
  }
} finally { server.close(); }
