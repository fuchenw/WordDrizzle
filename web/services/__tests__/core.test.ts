import 'fake-indexeddb/auto';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  db,
  getLearningWordsByBook,
  getUserSettings,
  setWordStatus,
  syncWordVocabStatus,
  updateUserSettings
} from '../db';
import { makeTerm, makeSentence } from '../learning';
import { empty } from '../learningWire.mjs';
import { previewLearningImport, commitLearningImport } from '../learningExchange';
import { WordLevel, WordStatus } from '../../types';
import { getFrequencyRank, rankToWordLevel, resolveWordLevel } from '../dictionary';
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

test('wordbook supports phrases and annotated YAML but refuses separate JSON bypass', () => {
  const words = parseWordbookFile('words:\n  dogs: 3\n  New York: W');
  assert.throws(()=>parseWordbookFile('[{"word":"dogs","level":3}]'));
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

test('wordbook handles prototype keys, top-level words entry, and reserved YAML characters', () => {
  const protoYaml = 'words:\n  constructor: 3\n  toString: w\n  valueOf: 2\n';
  const parsedProto = parseWordbookFile(protoYaml);
  assert.equal(Object.hasOwn(parsedProto, 'constructor'), true);
  assert.equal(parsedProto.constructor, '3');
  const toStringKey = getLemma('toString');
  const valueOfKey = getLemma('valueOf');
  assert.equal(Object.hasOwn(parsedProto, toStringKey), true);
  assert.equal(parsedProto[toStringKey], 'w');
  assert.equal(Object.hasOwn(parsedProto, valueOfKey), true);
  assert.equal(parsedProto[valueOfKey], '2');
  assert.deepEqual(parseWordbookFile(formatWordbookYaml(parsedProto)), parsedProto);

  // Confirm phrase-style prototype keys survive without Object.prototype collisions.
  const protoPhrases = parseWordbookFile('words:\n  "constructor ": 3\n  "toString ": w\n  "valueOf ": 2\n');
  assert.deepEqual(protoPhrases, { constructor: '3', [toStringKey]: 'w', [valueOfKey]: '2' });

  const topLevelWords = parseWordbookFile('words: 3\ncat: 2\n');
  assert.deepEqual(topLevelWords, { word: '3', cat: '2' });
  const annotatedHeader = parseWordbookFile('words: # block header\n  dog: 4 # ok\n');
  assert.deepEqual(annotatedHeader, { dog: '4' });

  const special = {
    'foo: bar': '1',
    'hash # tag': '2',
    'quote "it"': '3',
    "single 'it'": '4',
    'bracket [a]{b}': '5',
    'sym !&*|>?-@`': 'w'
  } as const;
  const serialized = formatWordbookYaml(special);
  assert.match(serialized, /"foo: bar": 1/);
  assert.match(serialized, /"hash # tag": 2/);
  assert.deepEqual(parseWordbookFile(serialized), special);
});

test('StarDict full-file cache guards out-of-bounds offset and size without throwing RangeError', async t => {
  const entry = { id: 'test-oob', label: '', folder: 'test', baseName: 'oob' };
  const idx = new ArrayBuffer(2 * 13);
  const view = new DataView(idx);
  const enc = new TextEncoder();
  // bad1 points beyond fullDictionary length; good sits within bounds.
  new Uint8Array(idx, 0, 4).set(enc.encode('bad1'));
  view.setUint32(5, 10);
  view.setUint32(9, 8);
  new Uint8Array(idx, 13, 4).set(enc.encode('good'));
  view.setUint32(18, 0);
  view.setUint32(22, 2);

  t.mock.method(globalThis, 'fetch', async (url: string) => {
    if (url.endsWith('.idx')) return new Response(idx);
    return new Response('ok', { status: 200 });
  });

  await loadStarDict(entry);
  assert.equal(await lookupStarDictDefinition(entry, 'bad1', { allowFallback: false }), null);
  assert.equal(await lookupStarDictDefinition(entry, 'good', { allowFallback: false }), 'ok');
});

test('vocab status sync populates per-book learning exports and updates known/ignored state', async t => {
  await db.open();
  t.after(() => db.close());
  await db.vocab.clear();
  await syncWordVocabStatus('ephemeral', '2', {
    translation: '短暂的，瞬息的',
    context: 'Fame is ephemeral.',
    bookId: 42
  });
  let learning = await getLearningWordsByBook(42);
  assert.equal(learning.length, 1);
  assert.equal(learning[0].word, 'ephemeral');
  assert.equal(learning[0].contextSentence, 'Fame is ephemeral.');

  await syncWordVocabStatus('ephemeral', '3', { translation: '', context: '', bookId: 42 });
  learning = await getLearningWordsByBook(42);
  assert.equal(learning.length, 1);
  assert.equal(learning[0].level, 3);
  assert.equal(learning[0].contextSentence, 'Fame is ephemeral.');

  await syncWordVocabStatus('ephemeral', 'w', { bookId: 42 });
  learning = await getLearningWordsByBook(42);
  assert.equal(learning.length, 0);
  const stored = await db.vocab.where('word').equals('ephemeral').first();
  assert.equal(stored?.status, WordStatus.Known);

  const current=makeTerm('ephemeral'), fresh=makeTerm('brand-new');
  const incoming={...empty(),terms:[current,fresh],sentences:[makeSentence(current.id,'Updated context.'),makeSentence(fresh.id,'A brand-new word.')],
    rating_events:[{id:'1'.repeat(32),term_id:current.id,at_ms:Date.now()+100,rating:'i',kind:'rating'},
      {id:'2'.repeat(32),term_id:fresh.id,at_ms:Date.now()+100,rating:'1',kind:'rating'}]};
  await commitLearningImport(await previewLearningImport(new TextEncoder().encode(JSON.stringify(incoming))));
  const updated = await db.vocab.where('word').equals('ephemeral').first();
  assert.equal(updated?.status, WordStatus.Ignored);
  assert.match(updated?.contextSentence, /Updated context\./);
  assert.match(updated?.contextSentence, /Fame is ephemeral\./);
  const settings = await getUserSettings();
  assert.equal(settings.knownWords.ephemeral, 'i');
  assert.equal(settings.knownWords['brand-new'], '1');
});

test('frequency rank maps nonlinearly to 0-4 tiers and unranked words fall into tier 4', () => {
  assert.equal(rankToWordLevel(1), WordLevel.Foundational);
  assert.equal(rankToWordLevel(3000), WordLevel.Foundational);
  assert.equal(rankToWordLevel(3001), WordLevel.Intermediate);
  assert.equal(rankToWordLevel(6000), WordLevel.Intermediate);
  assert.equal(rankToWordLevel(6001), WordLevel.Advanced);
  assert.equal(rankToWordLevel(10000), WordLevel.Advanced);
  assert.equal(rankToWordLevel(10001), WordLevel.Expert);
  assert.equal(rankToWordLevel(20000), WordLevel.Expert);
  assert.equal(rankToWordLevel(20001), WordLevel.Rare);
  assert.equal(rankToWordLevel(50000), WordLevel.Rare);
  assert.equal(rankToWordLevel(undefined), WordLevel.Rare);
  assert.equal(rankToWordLevel(0), WordLevel.Rare);

  const table = { the: 1, colours: 976, obscure: 15000, ephemeral: 21845 };
  assert.equal(getFrequencyRank('Colours', table), 976);
  assert.equal(getFrequencyRank('unlistedword', table), undefined);
  assert.equal(resolveWordLevel('Colours', undefined, table), WordLevel.Foundational);
  assert.equal(resolveWordLevel('obscure', undefined, table), WordLevel.Expert);
  assert.equal(resolveWordLevel('ephemeral', undefined, table), WordLevel.Rare);
  assert.equal(resolveWordLevel('unlistedword', undefined, table), WordLevel.Rare);
  // When frequency.json is absent, fall back gracefully to dictionary entry level.
  assert.equal(
    resolveWordLevel('dog', { lemma: 'dog', level: WordLevel.Expert, definition: '犬' }, {}),
    WordLevel.Expert
  );
});
