import JSZip from 'jszip';
import { parse } from 'acorn';
import { webkit, chromium } from 'playwright';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { once } from 'node:events';
import { strict as assert } from 'node:assert';
import { sampleBook, tocBook } from './fixture.mjs';

// A1: Check the executable in the shipped HTML, not comments, dictionary text or the Node harness.
function checkRuntime(html) {
  const css = html.match(/<style>([\s\S]*?)<\/style>/i)?.[1];
  assert.ok(css, 'Missing embedded reader styles');
  assert.doesNotMatch(css, /\bvar\s*\(\s*--/i, 'iOS 9.0 cannot resolve CSS variables');
  assert.match(css, /-webkit-transform\s*:\s*translate\(/i, 'Missing old WebKit gloss placement');
  const runtime = html.match(/<script>([\s\S]*?)<\/script>/i)?.[1];
  assert.ok(runtime, 'Missing embedded reader');
  const ast = parse(runtime, { ecmaVersion: 5, locations: true });
  const member = n => n.type === 'MemberExpression' && (n.computed ? n.property.value : n.property.name);
  const lists = new Set(['NodeList']);
  const isList = n => n && (lists.has(n.name) || member(n) === 'childNodes' ||
    (member(n) === 'prototype' && n.object.name === 'NodeList') ||
    (n.type === 'CallExpression' && member(n.callee) === 'querySelectorAll'));
  function visit(n) {
    if (!n || !n.type) return;
    if (n.type === 'VariableDeclarator' && isList(n.init)) lists.add(n.id.name);
    if (n.type === 'AssignmentExpression' && n.left.type === 'Identifier' && isList(n.right)) lists.add(n.left.name);
    const key = member(n);
    if (n.name === 'URLSearchParams' || ['URLSearchParams', 'replaceChildren', 'includes'].includes(key) ||
      (['entries', 'values'].includes(key) && (n.object.name === 'Object' || member(n.object) === 'Object')) ||
      (key === 'forEach' && isList(n.object))) {
      throw new Error('A1: unsupported iOS 9 API ' + (key || n.name) + ' at line ' + n.loc.start.line);
    }
    for (const child of Object.values(n)) {
      if (Array.isArray(child)) child.forEach(visit);
      else visit(child);
    }
  }
  visit(ast);
}

// Longer synthetic chapter: repeated normalized terms, real scroll, three pages before the ZIP boundary.
// Change only the embedded data, leaving the built CSS and runtime byte-for-byte intact.
async function matrixBook(html) {
  const zip = await JSZip.loadAsync(await sampleBook());
  const chapter = 'book/one.xhtml';
  const xml = await zip.file(chapter).async('string');
  zip.file(chapter, xml.replace('</body>', "<p>Dog and the dog's friend.</p><p>Frozen air ice.</p>" +
    '<p>Clouds pass above the meadow.</p>'.repeat(100) + '</body>'));
  const buffer = await zip.generateAsync({ type: 'nodebuffer', compression: 'DEFLATE' });
  const book = { name: 'Matrix.epub', size: buffer.length, source: buffer.toString('base64') };
  const data = { words: {
    dog: [2, '犬；小狗'], river: [1, '河流'], air: [2, '周围的大气层'], ice: [2, '冰冻的固态水']
  }, books: [book] };
  return html.replace(/(<script id="data" type="application\/json">)[\s\S]*?(<\/script>)/,
    (_, open, close) => open + JSON.stringify(data) + close);
}

// Observe actual handler effects, including duplicates with identical final DOM/storage values.
// Dispatch bubbling events on real descendants (WebKit lacks a portable Touch constructor).
function observeGestures() {
  const $ = s => document.querySelector(s);
  const calls = { lookup: 0, rate: 0, turn: 0 };
  const record = mutations => { calls.lookup += mutations.length; };
  const observer = new MutationObserver(record);
  observer.observe($('#term'), { childList: true, subtree: true, characterData: true });
  const setItem = Storage.prototype.setItem;
  Storage.prototype.setItem = function (key, value) {
    if (key === 'worddrizzle.ios9.words') calls.rate++;
    if (key.startsWith('worddrizzle.ios9.book.')) calls.turn++;
    return setItem.call(this, key, value);
  };
  const content = $('#content');
  const dogs = [...content.querySelectorAll('[data-word="dog"]')];
  const glosses = dogs.map(d => d.querySelector('em.wd-gloss'));
  const paragraphs = [...content.querySelectorAll('p')];
  const river = $('[data-word="river"]');
  const before = river.outerHTML;
  let changed = false;
  new MutationObserver(() => { changed = true; }).observe(river, {
    attributes: true, childList: true, characterData: true, subtree: true
  });
  window.scrollTo(0, 80);
  const top = window.scrollY;
  let target, x, y, first;
  return {
    send(type, { selector, through, dx = 0, dy = 0, id = 7, fingers = 1, other = false } = {}) {
      if (selector) {
        target = $(selector);
        const rect = target.getBoundingClientRect();
        x = rect.left + rect.width / 2;
        y = rect.top + rect.height / 2;
      }
      const point = { identifier: id, clientX: x + dx, clientY: y + dy, target };
      const options = { bubbles: true, cancelable: true };
      const event = type === 'click'
        ? new MouseEvent(type, { ...options, clientX: x, clientY: y, detail: 1 })
        : new Event(type, options);
      if (type !== 'click') {
        const touches = type === 'touchend' || type === 'touchcancel' ? [] : [point];
        if (type === 'touchstart' && !other) first = point;
        if (other) touches.unshift(first); // second finger starts/ends on a different control
        else if (fingers === 2) touches.push({ ...point, identifier: id + 1 });
        const targetTouches = touches.filter(t => t.target === target);
        Object.assign(event, { touches, targetTouches, changedTouches: [point] });
      }
      (through ? $(through) : target).dispatchEvent(event);
      record(observer.takeRecords());
      return { ...calls, prevented: event.defaultPrevented };
    },
    local() {
      return {
        count: dogs.length,
        stable: top > 0 && window.scrollY === top && !changed && document.contains(river) && river.outerHTML === before &&
          paragraphs.every(p => document.contains(p)) &&
          dogs.every((d, i) => document.contains(d) && d.contains(glosses[i])),
        classes: dogs.map(d => [...d.classList].find(c => /^r[1-5wi]$/.test(c))),
        glosses: glosses.map(g => g.getClientRects().length ? g.textContent : null)
      };
    }
  };
}

async function touchMatrix(page) {
  const probe = await page.evaluateHandle(observeGestures);
  const fire = (type, data) => probe.evaluate((p, args) => p.send(...args), [type, data]);
  const start = (selector, fingers) => fire('touchstart', { selector, fingers });
  const dog = '#content [data-word="dog"]';
  const expected = { lookup: 0, rate: 0, turn: 0 };
  const check = (actual, label, prevented) =>
    assert.deepEqual(actual, { ...expected, prevented }, label);
  const fast = async (selector, action) => {
    check(await start(selector), 'touchstart: ' + selector, false);
    if (action === 'lookup') {
      check(await fire('touchmove', { dx: 10, dy: -10 }), '10px is valid', false);
      await page.clock.runFor(499);
    }
    expected[action]++;
    check(await fire('touchend'), 'A2: synchronous ' + action, true);
    await page.clock.runFor(350);
    const { lookup, rate, turn } = await fire('click');
    assert.deepEqual({ lookup, rate, turn }, expected, 'A2: duplicate ' + action + ' at 350ms');
    if (action === 'rate') {
      await fire('click', { through: '#back' }); // same coordinates, different underlying control
      assert.ok(await page.locator('#reader').isVisible(), 'A2: ghost went through the closed rating popup');
    }
  };
  // A3: cancelled tracking must not revive when the finger returns to its origin.
  for (const gesture of ['x', 'y', 'two', 'pinch', 'cancel', 'wrong-id', 500, 600]) {
    check(await start(dog, gesture === 'two' ? 2 : 1), gesture, false);
    if (gesture === 'x' || gesture === 'y') {
      check(await fire('touchmove', gesture === 'x' ? { dx: 20 } : { dy: -11 }), 'scroll', false);
      check(await fire('touchmove'), 'return', false);
    }
    if (gesture === 'pinch') check(await fire('touchmove', { fingers: 2 }), 'pinch', false);
    if (gesture === 'cancel') check(await fire('touchcancel'), 'cancel', false);
    if (typeof gesture === 'number') await page.clock.runFor(gesture);
    check(await fire('touchend', gesture === 'wrong-id' ? { id: 9 } : {}), 'A3: ' + gesture, false);
    await page.clock.runFor(350);
    assert.equal((await fire('click')).lookup, 0, 'A3: delayed click after ' + gesture);
  }
  await start('#next');
  await fire('touchstart', { selector: dog, id: 8, other: true });
  await fire('touchend', { other: true, id: 8 });
  check(await fire('touchend', { selector: '#next' }), 'A3: second finger elsewhere', false);
  await page.clock.runFor(350);
  assert.equal((await fire('click')).turn, 0, 'A3: delayed click after two targets');
  for (const selector of ['#chapter', '#page-limit', '#file', '.picker', '#wordbook']) {
    check(await start(selector), selector, false);
    check(await fire('touchend'), selector, false);
  }

  // A5: all three occurrences across two paragraphs, including the gloss as a tap target.
  for (const [index, rating, gloss] of [[6, 'w', null], [1, '1', '犬'], [7, 'i', null]]) {
    await fast(dog + (rating === 'w' ? ' > em.wd-gloss' : ''), 'lookup');
    assert.equal(await page.locator('#term').textContent(), 'dog');
    await fast('#ratings button:nth-child(' + index + ')', 'rate');
    assert.deepEqual(await probe.evaluate(p => p.local()), {
      count: 3, stable: true, classes: Array(3).fill('r' + rating), glosses: Array(3).fill(gloss)
    }, 'A5: in-place update ' + rating);
  }
  const original = await page.evaluateHandle(() => {
    window.scrollTo(0, 80);
    return { node: document.querySelector('[data-word="river"]'), top: window.scrollY };
  });
  for (const name of ['ruby', 'freq', 'known']) {
    const selector = '#toggle-' + name;
    await start(selector);
    check(await fire('touchend'), 'M7: fast tap ' + name, true);
    assert.equal(await page.locator(selector).getAttribute('aria-pressed'), 'false');
    await page.clock.runFor(350);
    assert.ok((await fire('click')).prevented, 'M7: ghost toggle ' + name);
    assert.equal(await page.locator(selector).getAttribute('aria-pressed'), 'false');
    assert.ok(await original.evaluate(r => document.contains(r.node) && r.top > 0 && window.scrollY === r.top),
      'M7: touch toggle changed DOM/scroll: ' + name);
  }
  await original.dispose();
  await fast('#next', 'turn');
  await page.clock.runFor(99);
  assert.equal((await fire('click')).turn, 1, '449ms ghost');
  await page.clock.runFor(2);
  expected.turn++;
  assert.equal((await fire('click')).turn, expected.turn, '451ms normal click');
  assert.match(await page.locator('#progress').textContent(), /^3 \/ 3/);
  await fast('#prev', 'turn');
  await probe.dispose();
}

async function readingLayout(page) {
  const start = async () => {
    await page.reload();
    await page.locator('#books button').click();
    await page.locator('.wd-word[data-word="river"]').waitFor();
  };
  // A previously saved M1 preference object has neither of the new switches.
  await page.evaluate(() => localStorage.setItem('worddrizzle.ios9.preferences',
    JSON.stringify({ size: 21, level: 0, ruby: true })));
  await start();
  assert.ok(await page.locator('header').isHidden());
  const layout = await page.evaluate(() => {
    const rect = s => document.querySelector(s).getBoundingClientRect();
    const controls = ['#back', '#chapter', '#toggle-ruby', '#toggle-freq', '#toggle-known', '#reader-settings'].map(rect);
    const row = rect('#reader nav');
    const rb = rect('[data-word="river"] > .wd-rb');
    const gloss = rect('[data-word="river"] > .wd-gloss');
    return {
      height: row.height, y: rect('#content .wd-rb').top,
      oneRow: controls.every((r, i) => r.width > 0 && r.height > 0 && r.top >= row.top && r.bottom <= row.bottom &&
        r.right <= window.innerWidth && r.left >= (i ? controls[i - 1].right : 0)),
      gap: gloss.top - rb.bottom, offset: (gloss.left + gloss.right - rb.left - rb.right) / 2
    };
  });
  assert.ok(layout.oneRow && layout.height <= 56 && layout.y >= 0 && layout.y <= 90, JSON.stringify(layout));
  assert.ok(layout.gap >= -4 && layout.gap < 12 && Math.abs(layout.offset) <= 1, JSON.stringify(layout));
  const gloss = word => page.locator('[data-word="' + word + '"] > .wd-gloss').first();
  // Two adjacent short tokens with intentionally colliding translations.
  assert.ok(await gloss('air').isVisible());
  assert.ok(await gloss('ice').isHidden());
  assert.ok(await gloss('ice').evaluate(el => el.classList.contains('wd-gloss-overlap')));
  await page.locator('[data-word="air"] .wd-rb').click();
  await page.locator('#ratings button').nth(5).click();
  assert.ok(await gloss('ice').isVisible(), 'Rating the neighbour must release the hidden gloss');
  await page.locator('[data-word="dog"] .wd-rb').first().click();
  await page.locator('#ratings button').first().click();

  const ref = await page.evaluateHandle(() => {
    window.scrollTo(0, 100);
    return { node: document.querySelector('[data-word="river"]'), top: window.scrollY };
  });
  const stable = () => ref.evaluate(r => document.contains(r.node) && r.top > 0 && window.scrollY === r.top);
  const flags = async (ruby, freq, known) => {
    const actual = await page.evaluate(() => ['ruby', 'freq', 'known'].map(name => [
      !document.body.classList.contains('hide-' + name),
      document.getElementById('toggle-' + name).getAttribute('aria-pressed'),
      document.getElementById(name === 'ruby' ? name : 'pref-' + name).checked
    ]));
    assert.deepEqual(actual, [ruby, freq, known].map(v => [v, String(v), v]));
    // PC and iPad: 译 owns the gloss layer; 频/词 control only the background.
    const highlighted = word => page.locator('[data-word="' + word + '"] > .wd-rb').first()
      .evaluate(n => getComputedStyle(n).backgroundColor !== 'rgba(0, 0, 0, 0)');
    assert.equal(await highlighted('river'), freq);
    assert.equal(await highlighted('dog'), known);
    assert.equal(await gloss('river').isVisible(), ruby);
    assert.equal(await gloss('dog').isVisible(), ruby);
  };
  await flags(true, true, true);
  for (const [key, expected] of [['s', [true, false, true]], ['d', [true, false, false]], ['a', [false, false, false]]]) {
    await page.keyboard.press(key);
    await flags(...expected);
    assert.ok(await stable(), 'M7: shortcut changed DOM/scroll: ' + key);
  }
  await ref.dispose();
  await start();
  await flags(false, false, false);
  await page.locator('#reader-settings').click();
  await page.locator('#ruby').check();
  await page.locator('#pref-known').check();
  await page.locator('#done').click();
  await flags(true, false, true);
  await page.locator('#toggle-freq').click();
  await start();
  await flags(true, true, true);
  console.log('M7: one-row reader, gloss collision recovery and persistent layer controls passed', layout);
}

async function chapterMatrix(page) {
  const menu = page.locator('#chapter');
  const open = async (name, buffer) => {
    await page.locator('#file').setInputFiles({ name, buffer, mimeType: 'application/epub+zip' });
    await page.locator('#reader').waitFor();
  };
  const book = await tocBook(3);
  const broken = await JSZip.loadAsync(book);
  broken.file('book/toc/nav.xhtml', '<nav><a>broken');
  await open('broken-nav.epub', await broken.generateAsync({ type: 'nodebuffer' }));
  assert.match(await menu.locator('option').first().textContent(), /Opening$/);
  await page.locator('#back').tap();
  for (const version of [2, 3]) {
    await open('coast-' + version + '.epub', version === 2 ? await tocBook(2) : book);
    const titles = await menu.locator('option').allTextContents();
    assert.equal(titles.length, 4);
    assert.match(titles[0], /海岸序曲$/);
    assert.match(titles[1], /↳\s*Mist & Rain$/);
    assert.match(titles[2], /回到港湾$/);
    assert.match(titles[3], /第 4 节$/);
    assert.doesNotMatch(titles.join(' '), /\.xhtml/);
    await menu.selectOption('1');
    await page.locator('#content').filter({ hasText: 'Row 1:' }).waitFor();
    if (version === 2) await page.locator('#back').tap();
  }

  const progress = page.locator('#progress');
  const anchor = page.locator('#content p').filter({ hasText: /^Row 40:/ });
  const checkPosition = async (current, count) => {
    await anchor.waitFor();
    assert.equal(await menu.inputValue(), '1');
    assert.equal(await progress.textContent(), current + ' / ' + count + ' 页');
    assert.ok(await anchor.evaluate(row => {
      const rect = row.getBoundingClientRect();
      return rect.bottom > document.querySelector('#reader nav').getBoundingClientRect().bottom &&
        rect.top < document.querySelector('footer').getBoundingClientRect().top;
    }), 'M8: lost the visible passage after repagination');
  };
  const changeLimit = async (before, after) => {
    await page.locator('#reader-settings').tap();
    const select = page.locator('#page-limit');
    assert.equal(await select.inputValue(), String(before));
    await select.selectOption(String(after));
    await page.locator('#done').tap();
    await page.locator('#reader').waitFor();
    assert.equal(await page.evaluate(() => JSON.parse(localStorage.getItem('worddrizzle.ios9.preferences')).pageLimit), after);
  };
  for (let i = 0; i < 3; i++) await page.locator('#next').tap();
  await checkPosition(4, 5);
  await changeLimit(1300, 3000);
  await checkPosition(2, 3);
  await page.reload();
  await open('coast-3.epub', book);
  await checkPosition(2, 3);
  await changeLimit(3000, 12000);
  await checkPosition(1, 1);
  await changeLimit(12000, 1300);
  await checkPosition(4, 5);

  await changeLimit(1300, 12000);
  await menu.selectOption('3');
  await page.locator('#content').filter({ hasText: '海海' }).waitFor();
  assert.equal(await progress.textContent(), '1 / 2 页');
  assert.equal(await page.locator('#content').textContent(), '海'.repeat(11999));
  await page.locator('#next').tap();
  assert.equal(await page.locator('#content').textContent(), '🌊End');
  console.log('M8: EPUB2/3 nested titles, fallback, page limits, anchor and reload passed');
}

async function desktopMatrix(page) {
  const click = selector => page.locator(selector).first().click();
  const progress = async n => assert.equal(await page.locator('#progress').textContent(), n + ' / 3 页');
  const word = '#content [data-word="dog"]';
  // A4/A6: independent no-touch context, same-origin "diagnostic" canary; no real study records.
  const canary = 'worddrizzle.ios9.bench.words';
  const sentinel = '{"dog":"w","reserved":"2"}';
  await page.evaluate(([k, v]) => localStorage.setItem(k, v), [canary, sentinel]);
  await page.reload();
  await click('#books button');
  await page.locator(word).first().waitFor();
  assert.ok(await page.locator(word).first().evaluate(n => n.matches('.wd-word.freq')));
  await click(word);
  assert.equal(await page.locator('#term').textContent(), 'dog');
  await click('#ratings button');
  assert.equal(await page.locator('#content .r1').count(), 3);
  await click('#next');
  await progress(2);
  await page.keyboard.press('ArrowLeft');
  await progress(1);
  await page.keyboard.press('ArrowRight');
  await progress(2);
  await page.keyboard.press('Shift+ArrowRight');
  await progress(2);
  await page.locator('#prev').press('Enter');
  await progress(1);
  await page.locator('#next').press('Space');
  await progress(2);
  await click('#reader-settings');
  await page.locator('#wordbook').fill('words:\n  river: 5');
  await page.keyboard.press('ArrowRight');
  await click('#merge');
  await click('#done');
  await progress(2);
  await click('#next');
  await progress(3);
  await click('#next');
  await page.locator('#content').filter({ hasText: 'Evening' }).waitFor();
  await page.reload();
  await click('#books button');
  await page.locator('#content').filter({ hasText: 'Evening' }).waitFor();
  await click('#prev');
  await page.locator('#progress').filter({ hasText: '3 / 3' }).waitFor();
  await click('#prev');
  await click('#prev');
  await progress(1);
  assert.equal(await page.locator('#content .r1').count(), 3);
  assert.equal(await page.locator('#content [data-word="river"].r5').count(), 1);
  assert.equal(await page.evaluate(k => localStorage.getItem(k), canary), sentinel);
  assert.deepEqual(await page.evaluate(() => JSON.parse(localStorage.getItem('worddrizzle.ios9.words'))),
    { dog: '1', river: '5' });
}

const html = await readFile('dist-ipad/index.html', 'utf8');
checkRuntime(html);
console.log('A1: ES5 parse and iOS 9 API guard passed');
const matrix = await matrixBook(html);
const server = createServer((req, res) => {
  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
  res.end(req.url === '/matrix' ? matrix : html);
}).listen(0, '127.0.0.1');
await once(server, 'listening');
const url = 'http://127.0.0.1:' + server.address().port + '/';
async function readerPage(browser, errors, path, hasTouch) {
  const page = await browser.newPage({ viewport: { width: 768, height: 1024 }, hasTouch });
  page.setDefaultTimeout(15000);
  page.setDefaultNavigationTimeout(45000);
  page.on('pageerror', error => { errors.push(error.message); console.error(error); });
  page.on('request', request => { if (request.url() !== url + path) errors.push(request.url()); });
  await page.addInitScript(() => {
    for (const name of ['fetch', 'indexedDB', 'TextDecoder', 'TextEncoder']) {
      Object.defineProperty(window, name, { value: undefined });
    }
  });
  if (hasTouch && path === 'matrix') await page.clock.install({ time: new Date('2025-01-01T00:00:00Z') });
  await page.goto(url + path);
  return page;
}
try {
  for (const engine of [chromium, webkit]) {
    const chromiumOptions = process.env.BROWSER_CHANNEL === 'bundled'
      ? {}
      : { channel: process.env.BROWSER_CHANNEL || 'chrome' };
    const browser = await engine.launch(engine === chromium ? chromiumOptions : {});
    try {
      const errors = [];
      const touch = await readerPage(browser, errors, 'matrix', true);
      await touch.locator('#books button').tap();
      await touch.locator('#content [data-word="dog"]').first().waitFor();
      // Freeze browser time only after JSZip has opened the fixture; no wall-clock sleeps.
      await touch.clock.pauseAt(new Date('2025-01-01T00:01:00Z'));
      await touchMatrix(touch);
      await touch.close();
      const desktop = await readerPage(browser, errors, 'matrix', false);
      await desktopMatrix(desktop);
      await desktop.close();
      const layout = await readerPage(browser, errors, 'matrix', false);
      await readingLayout(layout);
      await layout.close();
      const chapters = await readerPage(browser, errors, '', true);
      await chapterMatrix(chapters);
      await chapters.close();
      assert.deepEqual(errors, []);
      console.log(engine.name(), 'A2–A6: fast taps, rejection, desktop keys, local DOM and persistence passed');

      // Retain actual Playwright taps and import coverage against the unmodified bundle.
      const page = await readerPage(browser, errors, '', true);
      const tap = selector => page.locator(selector).tap();
      await tap('#books button');
      await page.locator('article .wd-rb').filter({ hasText: /^dogs/ }).tap();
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
      await tap('#reader-settings');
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
