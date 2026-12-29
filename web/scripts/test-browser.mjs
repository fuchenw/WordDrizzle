import { readFile } from 'node:fs/promises';
import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { sampleBook } from './fixture.mjs';

const chromiumOptions =
  process.env.BROWSER_CHANNEL === 'bundled' ? {} : { channel: process.env.BROWSER_CHANNEL || 'chrome' };
const browser = await chromium.launch(chromiumOptions);
try {
  const page = await browser.newPage();
  page.setDefaultTimeout(12000);
  const errors = [];
  const requests = [];
  page.on('pageerror', (error) => {
    errors.push(error.message);
    console.error(error);
  });
  page.on('request', (request) => requests.push(request.url()));
  await page.route('**/public/data/coca20000.json', (route) =>
    route.fulfill({ json: { dog: { lemma: 'dog', level: 3, rank: 12345, definition: '犬' } } })
  );
  await page.route('**/public/data/frequency.json', (route) =>
    route.fulfill({ json: { dog: 12, dogs: 6001, the: 1 } })
  );
  await page.context().grantPermissions(['clipboard-read', 'clipboard-write']);
  async function download(button) {
    const [file] = await Promise.all([page.waitForEvent('download'), button.click()]);
    return readFile(await file.path(), 'utf8');
  }
  await page.goto(process.env.APP_URL || 'http://127.0.0.1:3000');
  await page.getByText('No books yet').waitFor();
  await page.locator('#epub-upload').setInputFiles({
    name: 'Morning.epub',
    mimeType: 'application/epub+zip',
    buffer: await sampleBook()
  });
  await page.getByText('Morning', { exact: true }).click();
  const frame = page.frameLocator('iframe').first();
  const dog = frame.locator('[data-word="dog"]');
  await dog.waitFor();
  assert.equal(await dog.getAttribute('data-level'), '2');
  assert.equal(await frame.locator('[data-surface="river"]').getAttribute('data-level'), '4');
  assert.ok(!requests.some((url) => /\.(dict|idx)$/.test(url)));
  await page.getByTitle('Toggle translations').click();
  await frame.locator('body.hide-ruby').waitFor();
  await dog.click();
  await page.getByText('词频 #6001', { exact: true }).waitFor();
  await page.getByRole('button', { name: '3', exact: true }).click();
  await frame.locator('.known-3').waitFor();
  assert.equal(await dog.getAttribute('data-level'), '');
  const csv = await download(page.getByTitle("Export this book's vocabulary"));
  assert.match(csv, /^\ufeffWord,Rating,LookupCount,Brief,ContextSentence,BookTitle,UpdatedAt/);
  assert.match(csv, /dog,3,1,犬,The dogs walk along the river\.,Morning,/);
  await page.getByTitle('Toggle bookmark').click();
  await page.getByText('Bookmarks', { exact: true }).click();
  await page.getByPlaceholder('Note').fill('Chapter one');
  await page.getByText('Close', { exact: true }).click();
  await page.getByText('Aa', { exact: true }).click();
  await page.getByLabel('Theme').selectOption('paper');
  await frame.locator('html[style*="F6F1E7"]').waitFor();
  await page.getByLabel('Theme').selectOption('night');
  await page.getByLabel('Hide gloss for').selectOption('2');
  await dog.locator('rt').waitFor({ state: 'detached' });
  assert.equal(
    await frame.locator('body').evaluate((el) => getComputedStyle(el).backgroundColor),
    'rgb(21, 27, 35)'
  );
  await page.getByLabel('Hide gloss for').selectOption('0');
  await dog.locator('rt').waitFor({ state: 'attached' });
  await page.getByText('Close', { exact: true }).click();
  await page.getByLabel('Back to library').click();
  await page.getByText('Data', { exact: true }).click();
  await page.getByText('Entries: 1').waitFor();
  await page.getByLabel('Import Ratings (YAML)').setInputFiles({
    name: 'words.yaml',
    mimeType: 'text/yaml',
    buffer: Buffer.from('words:\n  dogs: w\n  moon: 3')
  });
  await page.getByText('Entries: 2', { exact: true }).waitFor();
  await page.reload();
  await page.getByText('Morning', { exact: true }).click();
  await frame.locator('body.hide-ruby .known-w').waitFor();
  await page.getByText('Bookmarks', { exact: true }).click();
  assert.equal(await page.getByPlaceholder('Note').inputValue(), 'Chapter one');
  await page.getByText('Delete', { exact: true }).click();
  await page.getByPlaceholder('Note').waitFor({ state: 'detached' });
  await page.getByText('Close', { exact: true }).click();
  await frame.locator('p').evaluate((p) => {
    const words = p.querySelectorAll('rb');
    const range = document.createRange();
    range.setStart(words[6].firstChild, 0);
    range.setEnd(words[13].firstChild, words[13].textContent.length);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
  });
  const phrase = 'A small boat moves slowly under the bridge';
  await page.getByRole('heading', { name: phrase }).waitFor();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), phrase);
  await page.getByRole('button', { name: '2', exact: true }).click();
  await page.locator('.phrase-highlight-known-2').first().waitFor({ state: 'attached' });
  await page.getByLabel('Back to library').click();
  await page.getByRole('button', { name: /Vocab/ }).click();
  await page.getByLabel('Filter', { exact: true }).selectOption('Phrases');
  await page.getByText(phrase.toLowerCase(), { exact: true }).waitFor();
  await page.getByPlaceholder('Search words, books, examples').fill('Morning');
  await page.getByText(phrase.toLowerCase(), { exact: true }).waitFor();
  await page.getByText('Self-test').click();
  await page.keyboard.press('Space');
  await page.getByText('Examples').waitFor();
  await page.keyboard.press('4');
  await page.getByText('No words left in this view.').waitFor();
  await page.getByText('End quiz').click();
  await page.getByText('Export Anki CSV').click();
  const all = await download(page.getByText('Download CSV'));
  assert.ok(all.includes(phrase.toLowerCase() + ',4,1,'));
  await page.getByLabel('Since last export').check();
  console.log('Checking incremental CSV');
  await page.getByText('Download CSV').click();
  await page.getByText('No matching words.').waitFor();
  await page.getByText('Stats', { exact: true }).click();
  await page.getByText('Reading activity').waitFor();
  await page.getByText('Data', { exact: true }).click();
  const exportButton = page.getByText('Export Learning Records (JSON)');
  const doc = JSON.parse(await download(exportButton));
  const row = doc.vocab.find((w) => w.word_key === phrase.toLowerCase());
  assert.equal(row.book_title, 'Morning');
  assert.equal(row.rating, '4');
  assert.equal(row.lookup_count, 1);
  assert.ok(doc.vocab_events.length >= 3);
  assert.deepEqual(doc.reading_progress, []);
  const input = page.locator('input[accept=".json,application/json"]');
  const upload = (payload) =>
    input.setInputFiles({
      name: 'sync.json',
      mimeType: 'application/json',
      buffer: Buffer.from(JSON.stringify(payload))
    });
  await upload({ format_version: 1 });
  await page.getByText(/不再兼容旧版/).waitFor();
  doc.reading_sessions.push({
    id: 121,
    book_id: 'a'.repeat(64),
    date_key: '2026-01-01',
    duration_sec: 60,
    chars_read: 11
  });
  await upload(doc);
  await page.getByText(/Preview Merge/).waitFor();
  const backup = JSON.parse(await download(page.getByText('Confirm & Merge')));
  assert.ok(!backup.reading_sessions.some((s) => s.id === 121));
  await page.getByText(/Backup saved/).waitFor();
  const after = JSON.parse(await download(exportButton));
  assert.ok(after.reading_sessions.some((s) => s.id === 121));
  assert.deepEqual(after.vocab_events, doc.vocab_events);
  assert.ok(after.reading_sessions.some((s) => s.duration_sec > 0 && s.book_id === '0'.repeat(64)));
  console.log('Checking large EPUB');
  await page.getByText('Library', { exact: true }).click();
  await page
    .locator('#epub-upload')
    .setInputFiles({
      name: 'Large.epub',
      mimeType: 'application/epub+zip',
      buffer: await sampleBook('One dog walks here. ' + 'The book is on the table. '.repeat(500))
    });
  await page.getByText('Large', { exact: true }).click();
  const tail = frame.locator('rb').nth(3004);
  await tail.waitFor({ state: 'attached' });
  console.log('Checking cross-block selection');
  const first = frame.locator('h1 rb');
  await first.evaluate((el) => {
    const range = document.createRange();
    range.setStart(el.firstChild, 0);
    range.setEnd(document.querySelector('p rb').firstChild, 3);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
  });
  await page.getByRole('heading', { name: 'Morning One' }).waitFor();
  await page.getByRole('button', { name: 'i', exact: true }).click();
  await page.getByRole('heading', { name: 'Morning One' }).waitFor({ state: 'hidden' });
  const largeDog = frame.locator('[data-word="dog"]');
  console.log('Checking hover');
  await largeDog.hover();
  await largeDog.evaluate((el) => {
    window.reads = 0;
    const measure = Element.prototype.getBoundingClientRect;
    Element.prototype.getBoundingClientRect = function () {
      if (this.classList.contains('dialect-rt')) window.reads++;
      return measure.call(this);
    };
    el.dispatchEvent(new KeyboardEvent('keydown', { key: '3', bubbles: true }));
  });
  await frame.locator('.known-3').first().waitFor();
  await page.evaluate(
    () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve())))
  );
  await largeDog.evaluate((el) => {
    window.reads = 0;
    el.dispatchEvent(new KeyboardEvent('keydown', { key: '4', bubbles: true }));
  });
  await frame.locator('.known-4').first().waitFor();
  await page.evaluate(
    () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve())))
  );
  assert.equal(await largeDog.evaluate(() => window.reads), 0);
  assert.deepEqual(errors, []);
  console.log(
    'EPUB, theme, gloss, bookmark, clipboard, phrase highlight, quiz, CSV, Stats, sync and backup passed'
  );
} finally {
  await browser.close();
}
