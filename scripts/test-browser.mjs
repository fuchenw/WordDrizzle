import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { sampleBook } from './fixture.mjs';

const chromiumOptions = process.env.BROWSER_CHANNEL === 'bundled'
  ? {}
  : { channel: process.env.BROWSER_CHANNEL || 'chrome' };
const browser = await chromium.launch(chromiumOptions);
try {
  const page = await browser.newPage();
  page.setDefaultTimeout(12000);
  const errors = [];
  const requests = [];
  page.on('pageerror', error => { errors.push(error.message); console.error(error); });
  page.on('request', request => requests.push(request.url()));
  await page.goto(process.env.APP_URL || 'http://127.0.0.1:3000');
  await page.getByText('No books yet').waitFor();
  await page.locator('#epub-upload').setInputFiles({
    name: 'Morning.epub', mimeType: 'application/epub+zip', buffer: await sampleBook()
  });
  await page.getByText('Morning', { exact: true }).click();
  const frame = page.frameLocator('iframe').first();
  const dog = frame.locator('[data-word="dog"]');
  await dog.waitFor();
  assert.ok(!requests.some(url => /\.(dict|idx)$/.test(url)));
  await page.getByTitle('Toggle translations').click();
  await frame.locator('body.hide-ruby').waitFor();
  await dog.click();
  await page.getByRole('button', { name: '3', exact: true }).click();
  await frame.locator('.known-3').waitFor();
  await page.getByLabel('Back to library').click();
  await page.getByText('Data', { exact: true }).click();
  await page.getByText('Entries: 1').waitFor();
  await page.getByLabel('Import YAML/JSON').setInputFiles({
    name: 'words.yaml', mimeType: 'text/yaml', buffer: Buffer.from('words:\n  dogs: w\n  moon: 3')
  });
  await page.getByText('Entries: 2', { exact: true }).waitFor();
  await page.reload();
  await page.getByText('Morning', { exact: true }).click();
  await frame.locator('body.hide-ruby .known-w').waitFor();
  assert.deepEqual(errors, []);
  console.log('Library → EPUB → lookup → rating → Data → import → reload passed');
} finally {
  await browser.close();
}
