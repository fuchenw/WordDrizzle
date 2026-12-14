import 'fake-indexeddb/auto';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { db, getUserSettings, setWordStatus, updateUserSettings } from '../db';
import { normalizeSettings } from '../settings';
import { parseWordbookFile, formatWordbookYaml } from '../wordbook';
import { getLemma, truncateDefinition } from '../textProcessor';
import { loadStarDict, lookupStarDictDefinition, parseIdx } from '../stardict';

test('reading settings is side-effect free and patches are serialized', async () => {
  await getUserSettings();
  assert.equal(await db.settings.count(), 0);
  await Promise.all([setWordStatus('dog', '3'), setWordStatus('cat', 'w'), updateUserSettings({ showRuby: false })]);
  const saved = await getUserSettings();
  assert.equal(saved.knownWords.dog, '3');
  assert.equal(saved.knownWords.cat, 'w');
  assert.equal(saved.showRuby, false);
  assert.ok(saved.knownWordsUpdatedAt > 0);
  db.close();
});

test('old settings keep colors and fill missing shortcuts', () => {
  const normalized = normalizeSettings({ highlightColors: ['#abc'], shortcutShowRuby: '  X ' });
  assert.equal(normalized.highlightColors[0], '#abc');
  assert.equal(normalized.highlightColors.length, 5);
  assert.equal(normalized.shortcutShowRuby, 'x');
  assert.equal(normalized.shortcutShowKnownHighlights, 'd');
});

test('wordbook supports JSON, phrases and annotated YAML without overwriting on empty import', () => {
  const words = parseWordbookFile('[{"word":"dogs","level":3},{"term":"New York","status":"W"}]');
  assert.deepEqual(words, { dog: '3', 'New York': 'w' });
  assert.deepEqual(parseWordbookFile(formatWordbookYaml(words)), words);
  assert.deepEqual(parseWordbookFile('words:\n  dogs: 5 # comment'), { dog: '5' });
  for (const invalid of ['{', '{}', 'bad input', 'word: 2.5']) assert.throws(() => parseWordbookFile(invalid));
});

test('lemma normalization and ruby summaries', () => {
  assert.equal(getLemma('Went'), 'go');
  assert.equal(getLemma('children'), 'child');
  assert.equal(truncateDefinition('读; 阅读，读物'), '读；阅读');
});

function indexData() {
  const data = new ArrayBuffer(260 * 13);
  const view = new DataView(data);
  for (let n = 0; n < 260; n++) {
    const offset = n * 13;
    new Uint8Array(data, offset, 4).set(new TextEncoder().encode('a' + String(n).padStart(3, '0')));
    view.setUint32(offset + 5, n * 3);
    view.setUint32(offset + 9, 3);
  }
  return data;
}

test('sparse index handles first, last, block boundaries and truncation', () => {
  const lookup = parseIdx(indexData());
  for (const n of [0, 127, 128, 259]) {
    assert.deepEqual(lookup('a' + String(n).padStart(3, '0')), { offset: n * 3, size: 3 });
  }
  assert.equal(lookup('z'), undefined);
  assert.throws(() => parseIdx(indexData().slice(0, -1)));
});

test('simultaneous lookups share the index and request only the matching bytes', async t => {
  const entry = { id: 'test', label: '', folder: 'test', baseName: 'demo' };
  let requests = 0;
  t.mock.method(globalThis, 'fetch', async (url: string, options?: RequestInit) => {
    requests++;
    if (url.endsWith('.idx')) return new Response(indexData());
    assert.deepEqual(options?.headers, { Range: 'bytes=384-386' });
    return new Response('词', { status: 206 });
  });
  await Promise.all([loadStarDict(entry), loadStarDict(entry)]);
  assert.equal(await lookupStarDictDefinition(entry, 'A128', { allowFallback: false }), '词');
  assert.equal(requests, 2);
});
