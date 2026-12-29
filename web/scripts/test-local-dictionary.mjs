// Optional integration test with the user's local COCA and StarDict files.
import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { sampleBook } from './fixture.mjs';

const options = process.env.BROWSER_CHANNEL === 'bundled' ? {} : { channel: process.env.BROWSER_CHANNEL || 'chrome' };
const browser = await chromium.launch(options);
try {
  const page = await browser.newPage();
  page.setDefaultTimeout(15000);
  await page.goto(process.env.APP_URL || 'http://127.0.0.1:4173');
  await page.locator('#epub-upload').setInputFiles({
    name: 'Trip.epub', mimeType: 'application/epub+zip', buffer: await sampleBook()
  });
  await page.getByText('Trip', { exact: true }).click();
  const frame = page.frameLocator('iframe').first();
  for (const word of ['dog', 'river']) {
    const [response] = await Promise.all([
      page.waitForResponse(r => r.url().endsWith('.dict')),
      frame.locator('[data-word="' + word + '"]').click()
    ]);
    assert.equal(response.status(), 206);
    const definition = (await response.body()).toString('utf8').trim();
    assert.ok(definition && !definition.includes('<!doctype'));
    await page.getByText(/词频 #[1-9][0-9]*/).waitFor();
    await page.locator('p.italic').filter({ hasText: definition.split('\n')[0].trim() }).waitFor();
    await page.getByRole('button', { name: '3', exact: true }).click();
  }
  await page.getByLabel('Back to library').click();
  await page.getByRole('button', { name: 'Data' }).click();
  await page.getByText('Dictionary index ready.').waitFor();
  console.log('Local COCA ranks, two ranged StarDict definitions and dictionary status passed');
} finally {
  await browser.close();
}
