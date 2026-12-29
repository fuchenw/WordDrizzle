import 'fake-indexeddb/auto';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { interval, overdue } from '../srs';
import { csvRows, csvText } from '../export';
import {
  db,
  mergeContextSentences,
  recordLookup,
  syncWordVocabStatus,
  getUserSettings,
  readLearningRows
} from '../db';
import { makeTerm } from '../learning';
import { empty } from '../learningWire.mjs';
import { previewLearningImport,commitLearningImport } from '../learningExchange';
import { WordStatus, VocabWord } from '../../types';
import { KNOWN_STATUS_OPTIONS } from '../readerStyles';
const w: VocabWord = {
  word: 'Morning, "friend"',
  rating: '1',
  level: 1,
  lookupCount: 2,
  translation: '你好,\n早安',
  bookTitle: 'A\rB',
  status: WordStatus.Learning,
  addedDate: 100,
  updatedAt: 0
};
test('native SRS thresholds and deadlines', () => {
  KNOWN_STATUS_OPTIONS.forEach((rating, i) => {
    const n = [43200, 172800, 518400, 1296000, 0, 0, 0][i];
    assert.equal(interval(rating, 2), n);
    assert.equal(interval(rating, 3), n / 2);
    assert.equal(overdue({ ...w, rating }, n), n ? 0 : -1);
  });
  assert.equal(overdue({ ...w, updatedAt: 1500 }, 43201), -0.5);
  assert.equal(overdue({ ...w, lookupCount: 3 }, 21600), 0);
});
test('RFC 4180 all columns, BOM, CRLF, filters', () => {
  assert.equal(
    csvText([w]),
    '\ufeffWord,Rating,LookupCount,Brief,ContextSentence,BookTitle,UpdatedAt\r\n"Morning, ""friend""",1,2,"你好,\n早安",,"A\rB",1970-01-01T00:00:00.000Z\r\n'
  );
  assert.deepEqual(csvRows([w, { ...w, rating: '5' }, { ...w, lookupCount: 1 }], true, true), [w]);
  assert.deepEqual(csvRows([w], true, true, 0), []);
});
test('deduplicated contexts and UTF-16 cap', () => {
  assert.equal(
    mergeContextSentences('Old | Hello world | X', 'HELLO  world | New'),
    'HELLO world | New | Old'
  );
  assert.equal(mergeContextSentences('Old', ''), 'Old');
  assert.equal(mergeContextSentences('', 'a'.repeat(599) + '😀').length, 599);
});
test('rating writes phrase, CFI, history and count atomically; repeat sync is idempotent', async () => {
  const word = 'a long phrase of six words';
  await recordLookup(word);
  await syncWordVocabStatus(word, '5', { bookTitle: '小说', bookId: 1, cfi: 'cfi', context: 'Sentence.' });
  await syncWordVocabStatus(word, 'w');
  assert.equal((await db.vocab.get({ word })).lookupCount, 1);
  assert.equal((await db.annotations.toArray())[0].status, '5');
  assert.equal((await getUserSettings()).knownWords[word], 'w');
  const events = await db.vocabEvents.toArray();
  assert.equal(events.length, 2);
  const term=makeTerm(word);
  const incoming={...empty(),terms:[term],lookup_baselines:[{term_id:term.id,count:9}],
    reading_events:[{id:'f'.repeat(32),at_ms:null,day:'2026-12-21',utc_offset_min:null,duration_ms:60000,chars_read:100}]};
  for(let i=0;i<2;i++) await commitLearningImport(await previewLearningImport(new TextEncoder().encode(JSON.stringify(incoming))));
  const stored=await readLearningRows();
  assert.equal(stored.reading_events.length,1);
  assert.equal(stored.rating_events.length,2);
  const saved=await db.vocab.get({word});
  assert.equal(saved.bookTitle,'小说');
  assert.equal(saved.lookupCount,10); // legacy baseline 9 plus independent new lookup event.
  assert.equal(saved.rating,'w');
  db.close();
});
