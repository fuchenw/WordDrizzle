import { webkit } from 'playwright';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { readFile, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';

const production = 'WordDrizzle-TouchOpt.html';
const bench = 'WordDrizzle-TouchOpt-Bench.html';
const files = new Map([['/', '<!doctype html><title>WordDrizzle benchmark setup</title>']]);
for (const file of [production, bench]) {
  files.set('/' + file, await readFile('dist-ipad/' + file, 'utf8'));
}
const server = createServer((req, res) => {
  const body = files.get(req.url);
  res.writeHead(body ? 200 : 404, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
  res.end(body || 'Not found');
}).listen(0, '127.0.0.1');
await once(server, 'listening');
const origin = 'http://127.0.0.1:' + server.address().port;

const word = '#content [data-word="dog"]';
const counts = { lookup: 30, rating: 30, page: 10, chapter: 10 };
const units = 'ms';
const timing = {
  touchendListenerToHandler: s => s.handlerStart - s.touchend,
  handler: s => s.handlerEnd - s.handlerStart,
  afterHandlerToRAF: s => s.nextRAF - s.handlerEnd,
  touchendToRAF: s => s.nextRAF - s.touchend
};
const notes = 'Cloud/headless WebKit with synthetic EPUB and dictionary. Not iPad Air 2 or iOS 9 timing. ' +
  'touchend is the app listener entry, not hardware release or browser dispatch latency. ' +
  'nextRAF is a callback before paint, not proof of pixels presented. Cross-chapter handler includes EPUB load/render.';

async function pageFor(browser, errors) {
  const page = await browser.newPage({ viewport: { width: 768, height: 1024 }, hasTouch: true });
  page.setDefaultTimeout(15000);
  page.on('pageerror', error => errors.push(error.message));
  await page.route('**/*', route => {
    if ([...files.keys()].some(path => route.request().url() === origin + path)) return route.continue();
    errors.push('Unexpected request: ' + route.request().url());
    return route.abort();
  });
  return page;
}

function snapshot(page) {
  return page.evaluate(() => window.__WD_METRICS__.snapshot());
}
function tap(page, selector) {
  return page.locator(selector).first().tap();
}
async function openBook(page, file) {
  await page.goto(origin + '/' + file);
  await tap(page, '#books button');
  await page.locator('#content [data-word]').first().waitFor();
}
async function position(page) {
  const chapter = Number(await page.locator('#chapter').inputValue());
  const progress = (await page.locator('#progress').textContent()).match(/^(\d+) \/ (\d+) 页$/);
  assert.ok(progress, 'Reader progress was not rendered');
  return { chapter, page: Number(progress[1]), total: Number(progress[2]) };
}

async function readOnlyCheck(page) {
  const result = await page.evaluate(() => {
    const api = window.__WD_METRICS__;
    const state = api.snapshot();
    try {
      state.samples[0].action = 'tampered';
      state.samples.length = 0;
      state.duplicateClicks = 99;
    } catch (_) { /* frozen snapshots are also supported */ }
    return api.snapshot();
  });
  assert.equal(result.samples[0].action, 'lookup', 'A7 sample objects must not expose mutable metrics');
  assert.equal(result.samples.length, 1, 'A7 snapshot should not expose a mutable list');
  assert.equal(result.duplicateClicks, 0, 'A7 snapshot should not expose mutable counters');
}

async function verifyCounters(page, sampleCount) {
  const previous = await position(page);
  const prevented = await page.locator('#prev').evaluate(node => {
    // Deliberate cancellation and its synthesized delayed click. Not counted in timing.
    const rect = node.getBoundingClientRect();
    const point = { identifier: 17, target: node, clientX: rect.x + 8, clientY: rect.y + 8 };
    const event = type => Object.assign(new Event(type, { bubbles: true, cancelable: true }), {
      touches: type === 'touchstart' ? [point] : [], changedTouches: [point]
    });
    node.dispatchEvent(event('touchstart'));
    node.dispatchEvent(event('touchcancel'));
    return !node.dispatchEvent(new MouseEvent('click', {
      bubbles: true, cancelable: true, detail: 1, clientX: point.clientX, clientY: point.clientY
    }));
  });
  assert.ok(prevented, 'The synthetic ghost click should be prevented');
  assert.deepEqual(await position(page), previous, 'Cancelled gesture must not turn the page');
  const data = await snapshot(page);
  assert.equal(data.samples.length, sampleCount, 'Rejected gesture added a timing sample');
  assert.equal(data.cancelledGestures, 1, 'Cancelled gesture counter not updated');
  assert.equal(data.duplicateClicks, 1, 'Suppressed click counter not updated');
}

async function measure(page) {
  await openBook(page, bench);
  await page.locator('#wd-bench-panel').waitFor({ state: 'attached' });
  assert.deepEqual(await snapshot(page), { samples: [], duplicateClicks: 0, cancelledGestures: 0 });
  const initial = await position(page);
  assert.deepEqual(initial, { chapter: 0, page: 1, total: 2 });
  await page.locator(word).first().waitFor();
  let completed = 0;
  async function sample(selector, action) {
    await tap(page, selector);
    const expected = ++completed;
    await page.waitForFunction(n => window.__WD_METRICS__.snapshot().samples.length >= n, expected);
    const data = await snapshot(page);
    assert.equal(data.samples.length, expected, 'Expected one sample per ' + action + ' tap');
    const entry = data.samples[expected - 1];
    assert.equal(entry.action, action, 'Unexpected measured action for ' + selector);
    const stamps = [entry.touchend, entry.handlerStart, entry.handlerEnd, entry.nextRAF];
    assert.ok(stamps.every((value, i) => Number.isFinite(value) && value >= (i ? stamps[i - 1] : 0)),
      'A7 timestamps must be finite and nondecreasing: ' + JSON.stringify(entry));
  }
  for (let i = 0; i < counts.lookup; i++) {
    await sample(word, 'lookup');
    await page.locator('#lookup').waitFor();
    assert.equal(await page.locator('#term').textContent(), 'dog');
    if (!i) await readOnlyCheck(page);
    const rating = i % 2 + 1;
    await sample('#ratings button:nth-child(' + rating + ')', 'rating');
    await page.locator('#lookup').waitFor({ state: 'hidden' });
    assert.ok((await page.locator(word).first().getAttribute('class')).split(/\s+/).includes('r' + rating));
  }
  for (let i = 0; i < counts.page; i++) {
    await sample(i % 2 ? '#prev' : '#next', 'page');
    assert.deepEqual(await position(page), { ...initial, page: i % 2 ? 1 : 2 });
  }
  // Put the reader on the chapter boundary without injecting an extra measured tap.
  await page.keyboard.press('ArrowRight');
  assert.deepEqual(await position(page), { ...initial, page: 2 });
  for (let i = 0; i < counts.chapter; i++) {
    await sample(i % 2 ? '#prev' : '#next', 'chapter');
    assert.deepEqual(await position(page), { ...initial, chapter: i % 2 ? 0 : 1, page: i % 2 ? 2 : 1 });
  }
  const result = await snapshot(page);
  assert.equal(result.samples.length, Object.values(counts).reduce((a, b) => a + b, 0));
  assert.equal(result.duplicateClicks, 0, 'Native taps should not need a delayed-click fallback in this browser');
  assert.equal(result.cancelledGestures, 0, 'Clean taps should not be recorded as cancelled');
  assert.match(await page.locator('#wd-bench-panel').textContent(), /样本 80/);
  await verifyCounters(page, result.samples.length);
  assert.match(await page.locator('#wd-bench-panel').textContent(), /拦截点击 1 .* 取消手势 1/);
  return result;
}

async function verifyStorage(page) {
  const prodPrefix = 'worddrizzle.ios9.';
  const benchPrefix = prodPrefix + 'bench.';
  await page.addInitScript(() => {
    window.__wdBenchStorageAudit = [];
    for (const method of ['getItem', 'setItem', 'removeItem', 'clear']) {
      const original = Storage.prototype[method];
      Storage.prototype[method] = function (...args) {
        window.__wdBenchStorageAudit.push([method, args[0] || '']);
        return original.apply(this, args);
      };
    }
  });
  await page.goto(origin + '/');
  const prodWords = { dog: '5', prodcanary: 'w' };
  const benchWords = { dog: '4', benchcanary: 'i' };
  await page.evaluate(([prodKey, benchKey, a, b]) => {
    localStorage.setItem(prodKey + 'words', JSON.stringify(a));
    localStorage.setItem(benchKey + 'words', JSON.stringify(b));
  }, [prodPrefix, benchPrefix, prodWords, benchWords]);

  async function assertIsolation(prefix) {
    const audit = await page.evaluate(() => window.__wdBenchStorageAudit);
    const belongs = key => key.startsWith(prefix) && (prefix === benchPrefix || !key.startsWith(benchPrefix));
    assert.ok(audit.some(([method, key]) => method === 'getItem' && key === prefix + 'words'));
    assert.ok(audit.some(([method, key]) => method === 'setItem' && key === prefix + 'words'));
    assert.ok(audit.every(([method, key]) => method !== 'clear' && belongs(key)),
      'Wrong localStorage namespace: ' + JSON.stringify(audit));
  }

  for (const [file, prefix, before, after] of [[bench, benchPrefix, '4', '2'], [production, prodPrefix, '5', '3']]) {
    await openBook(page, file);
    const isBench = file === bench;
    assert.equal(await page.evaluate(() => typeof window.__WD_METRICS__), isBench ? 'object' : 'undefined');
    assert.equal(await page.locator('#wd-bench-panel').count(), isBench ? 1 : 0);
    assert.ok((await page.locator(word).first().getAttribute('class')).split(/\s+/).includes('r' + before));
    await tap(page, word);
    await page.locator('#lookup').waitFor();
    await tap(page, '#ratings button:nth-child(' + after + ')');
    await page.locator('#lookup').waitFor({ state: 'hidden' });
    await assertIsolation(prefix);
  }

  const actual = await page.evaluate(([prodKey, benchKey]) => [
    JSON.parse(localStorage.getItem(prodKey + 'words')), JSON.parse(localStorage.getItem(benchKey + 'words'))
  ], [prodPrefix, benchPrefix]);
  assert.deepEqual(actual, [{ ...prodWords, dog: '3' }, { ...benchWords, dog: '2' }]);
}

function summarize(values) {
  values.sort((a, b) => a - b);
  const n = values.length;
  const median = n % 2 ? values[(n - 1) / 2] : (values[n / 2 - 1] + values[n / 2]) / 2;
  const rounded = x => Number(x.toFixed(3));
  return { median: rounded(median), p95: rounded(values[Math.ceil(n * 0.95) - 1]), max: rounded(values[n - 1]) };
}

let browser;
try {
  browser = await webkit.launch({ headless: true });
  const errors = [];
  const measured = await pageFor(browser, errors);
  const data = await measure(measured);
  await measured.close();
  const isolated = await pageFor(browser, errors);
  await verifyStorage(isolated); // Same origin; distinct new context from timing run.
  await isolated.close();
  assert.deepEqual(errors, []);

  const summary = Object.fromEntries(Object.entries(counts).map(([action, count]) => {
    const rows = data.samples.filter(s => s.action === action);
    assert.equal(rows.length, count);
    return [action, {
      count,
      ...Object.fromEntries(Object.entries(timing).map(([metric, read]) => [metric, summarize(rows.map(read))]))
    }];
  }));
  const report = {
    schemaVersion: 1, engine: 'WebKit', engineVersion: browser.version(), units, method: notes,
    p95: 'nearest rank', storageIsolation: 'pass (both directions, same origin)',
    counters: { normal: { duplicateClicks: data.duplicateClicks, cancelledGestures: data.cancelledGestures },
      intentionalCancellationProbe: { duplicateClicks: 1, cancelledGestures: 1 } },
    summary, samples: data.samples
  };
  const lines = [
    '# WordDrizzle iPad Bench (A7)', '', notes, '',
    'WebKit ' + report.engineVersion + '; same-origin storage isolation passed in both directions.',
    'Normal run: 0 suppressed clicks, 0 cancellations. Intentional cancellation test: 1 of each, no sample.',
    'Capture points: touchend listener entry → handler start → handler settlement → next RAF.',
    'Median and nearest-rank P95; units: ms.', '',
    '| Action | Samples | Interval | Median | P95 | Max |',
    '| --- | ---: | --- | ---: | ---: | ---: |'
  ];
  for (const [action, { count, ...metrics }] of Object.entries(summary)) {
    for (const [metric, { median, p95, max }] of Object.entries(metrics)) {
      lines.push('| ' + [action, count, metric, median, p95, max].join(' | ') + ' |');
    }
  }
  await writeFile('dist-ipad/bench-report.json', JSON.stringify(report, null, 2) + '\n');
  await writeFile('dist-ipad/bench-report.md', lines.join('\n') + '\n');
  console.log('A7: WebKit 80 touch samples (30 lookup / 30 rating / 10 page / 10 chapter); isolation passed, reports written');
} finally {
  try { await browser?.close(); } finally { await new Promise(resolve => server.close(resolve)); }
}
