import assert from 'node:assert/strict';
import { test, type TestContext } from 'node:test';
import { formatWordbookYaml, parseWordbookFile } from '../wordbook';
import {
  mergeNativeSync, normalizeWordKey, parseNativeSync, restoreNativeSync,
  serializeNativeSync, validateNativeSync, type NativeSyncDocument
} from '../nativeSync';

const paragraph = 'Hi 😀 世界.';
const second = 'Tea & toast.';
const early = 1_760_000_001_000;
const later = early + 1_000;
const bookA = 'a'.repeat(64);
const bookB = 'b'.repeat(64);
const stamp = '2025-10-09T08:53:21.000Z';
const bookC = 'c'.repeat(64);
const bookD = 'd'.repeat(64);

function word(word_key: string, rating: string, updated_at = early) {
  return {
    word_key, rating, book_title: null, context_sentence: null, book_id: null, chapter_index: null,
    char_offset: null, updated_at, lookup_count: 0
  };
}
function anchor(book_id: string, chapter_index: number, para_index: number, char_offset: number, updated_at = early) {
  return { book_id, chapter_index, para_index, char_offset, updated_at };
}
function envelope(vocab: unknown[] = [], reading_progress: unknown[] = []): NativeSyncDocument {
  return validateNativeSync({ format_version: 2, exported_at: stamp, source_platform: 'web', vocab, reading_progress });
}

test('JSON v2 round-trips Unicode, UTC metadata and anchored/standalone entries without mutable aliases', () => {
  const anchored = {
    ...word(normalizeWordKey('  CAFE\u0301 '), '5'), context_sentence: paragraph, book_id: bookA, chapter_index: 0, char_offset: 3
  };
  const raw = { format_version: 2, exported_at: stamp, source_platform: 'ios9-native',
    vocab: [word('tea', 'w'), anchored], reading_progress: [anchor(bookA, 1, 2, 0)] };
  const doc = validateNativeSync(raw);
  assert.equal(normalizeWordKey('  CAFE\u0301 '), 'café');
  assert.deepEqual(doc.vocab.map(entry => entry.word_key), ['café', 'tea']);
  assert.equal(doc.vocab[0].context_sentence, paragraph);
  assert.equal(doc.source_platform, 'ios9-native');
  assert.equal(doc.exported_at, stamp);
  assert.deepEqual(parseNativeSync(serializeNativeSync(doc)), doc);
  anchored.rating = '1';
  raw.reading_progress[0].char_offset = 44;
  assert.equal(doc.vocab[0].rating, '5');
  assert.equal(doc.reading_progress[0].char_offset, 0);
});

test('JSON v2 merges by key and updated_at; newer wins, ties preserve local, omissions do not delete', () => {
  const local = envelope([
    word('cat', '2'), word('dog', '4', later), word('crow', 'i'), word('keep', 'w'), word('same', '3')
  ], [
    anchor(bookA, 0, 1, 3), anchor(bookB, 1, 0, 8, later),
    anchor(bookC, 2, 0, 2)
  ]);
  const incoming = validateNativeSync({
    ...envelope([
      word('cat', '5', later), word('dog', '1'), word('crow', 'w'), word('new', '1'), word('same', '3')
    ], [
      anchor(bookA, 1, 2, 99, later), anchor(bookB, 5, 4, 40), anchor(bookD, 0, 0, 0)
    ]),
    source_platform: 'ios9-html'
  });
  const localBefore = structuredClone(local);
  const incomingBefore = structuredClone(incoming);
  const { merged, backup, conflicts } = mergeNativeSync(local, serializeNativeSync(incoming));
  assert.equal(merged.source_platform, 'web');
  assert.deepEqual(Object.fromEntries(merged.vocab.map(entry => [entry.word_key, entry.rating])), {
    cat: '5', crow: 'i', dog: '4', keep: 'w', new: '1', same: '3'
  });
  assert.deepEqual(merged.reading_progress.map(entry => [entry.book_id, entry.chapter_index, entry.para_index, entry.char_offset]), [
    [bookA, 1, 2, 99], [bookB, 1, 0, 8], [bookC, 2, 0, 2], [bookD, 0, 0, 0]
  ]);
  assert.deepEqual(conflicts.map(c => [c.table, c.key, c.reason, c.winner]).sort(), [
    ['reading_progress', bookA, 'newer-incoming', 'incoming'],
    ['reading_progress', bookB, 'newer-local', 'local'],
    ['vocab', 'cat', 'newer-incoming', 'incoming'],
    ['vocab', 'crow', 'same-timestamp', 'local'],
    ['vocab', 'dog', 'newer-local', 'local']
  ]);
  assert.deepEqual(conflicts.find(c => c.table === 'vocab' && c.key === 'cat')?.local, word('cat', '2'));
  assert.deepEqual(conflicts.find(c => c.table === 'vocab' && c.key === 'cat')?.incoming, word('cat', '5', later));
  assert.deepEqual(local, localBefore);
  assert.deepEqual(incoming, incomingBefore);
  assert.deepEqual(backup, localBefore);
  assert.ok(Object.isFrozen(backup) && Object.isFrozen(backup.vocab) && Object.isFrozen(backup.vocab[0]));
  assert.ok(Object.isFrozen(backup.reading_progress) && Object.isFrozen(backup.reading_progress[0]));
  const restored = restoreNativeSync(backup);
  assert.deepEqual(restored, localBefore);
  merged.vocab[0].context_sentence = 'Changed after import.';
  restored.vocab[0].context_sentence = 'Changed after rollback.';
  assert.equal(backup.vocab[0].context_sentence, null);
  assert.equal(local.vocab[0].context_sentence, null);
  assert.equal(incoming.vocab[0].context_sentence, null);
  // Re-importing a document does not double-count any existing entries.
  const repeated = mergeNativeSync(merged, incoming);
  assert.deepEqual(repeated.merged, merged);
});

test('malformed JSON v2 fails closed without altering local progress', () => {
  const local = envelope([word('valid', '3')], [anchor(bookA, 0, 1, 0)]);
  const snapshot = structuredClone(local);
  const invalid = [
    null,
    { ...local, format_version: 1 },
    { ...local, format_version: 3 },
    { ...local, format_version: '2' },
    { ...local, exported_at: '2025-02-30T00:00:00Z' },
    { ...local, exported_at: '2025-10-09T08:53:21+01:00' },
    { ...local, source_platform: 'desktop' },
    { ...local, unknown: true },
    { ...local, vocab: {} },
    { ...local, vocab: [word(' ', '3')] },
    { ...local, vocab: [word('dog', '9')] },
    { ...local, vocab: [{ ...word('dog', '1'), updated_at: 0.5 }] },
    { ...local, vocab: [{ ...word('dog', '1'), updated_at: Number.MAX_SAFE_INTEGER + 1 }] },
    { ...local, vocab: [{ ...word('dog', '1'), context_sentence: 7 }] },
    { ...local, vocab: [{ ...word('dog', '1'), book_id: bookA }] },
    { ...local, vocab: [word('café', '1'), word('café', '2')] },
    { ...local, vocab: [word('  CAFÉ', '1')] },
    { ...local, reading_progress: [anchor(bookA.toUpperCase(), 0, 0, 0)] },
    { ...local, reading_progress: [anchor(bookA, 0, 0, -1)] },
    { ...local, reading_progress: [anchor(bookA, 0, 0, 0), anchor(bookA, 1, 0, 0)] },
    { ...local, reading_progress: [{ ...anchor(bookA, 0, 0, 0), page: 8 }] }
  ];
  for (const document of invalid) {
    const json = JSON.stringify(document);
    assert.throws(() => parseNativeSync(json), json);
    assert.throws(() => mergeNativeSync(local, json), json);
    assert.deepEqual(local, snapshot);
  }
  const validJson = serializeNativeSync(local);
  const duplicateVersion = validJson.replace('"format_version":', '"format_version": 2, "format_version":');
  const duplicateRating = validJson.replace('"rating":', () =>
    '"rati\\u006eg": "5", "rating":');
  assert.throws(() => parseNativeSync(duplicateVersion));
  assert.throws(() => parseNativeSync(duplicateRating));
  assert.throws(() => parseNativeSync('{"format_version":2,'));
  assert.throws(() => mergeNativeSync(local, 'broken'));
  assert.deepEqual(local, snapshot);
});

// Golden exchange data uses the exact Objective-C v2 field names, arbitrary
// NSJSONSerialization key order, seconds-only UTC and real integer millisecond stamps.
function yamlEnvelope(raw: string) {
  const words = parseWordbookFile(raw, 'wordbook.yaml');
  return envelope(Object.entries(words).map(([key, rating]) => word(normalizeWordKey(key), rating, 0)));
}

test('U7 Web YAML accepts all seven ratings and annotations without inventing native anchors', () => {
  const words = { tea: '1', coffee: '2', cat: '3', dog: '4', river: '5', 'New York': 'w', 'Cafe\u0301 Noir': 'i' } as const;
  const yaml = formatWordbookYaml(words);
  assert.match(yaml, /^words:\n  /m);
  assert.deepEqual(parseWordbookFile(yaml), words);
  const annotated = '\ufeff' + yaml.replace('New York: w', "New York: 'W' # marked")
    .replace('Noir: i', 'Noir: "I" # ignored').replace(/\n/g, '\r\n');
  const expected = envelope([
    word('tea', '1', 0), word('coffee', '2', 0), word('cat', '3', 0), word('dog', '4', 0),
    word('river', '5', 0), word('new york', 'w', 0), word('café noir', 'i', 0)
  ]);
  assert.deepEqual(yamlEnvelope(yaml), expected);
  assert.deepEqual(yamlEnvelope(annotated), expected);
  for (const bad of ['# empty', 'words:\n  # empty', 'words:\n  tea: 0', 'words:\n  tea: 6', 'words:\n  tea: x']) {
    assert.throws(() => yamlEnvelope(bad));
  }
  // Distinct Web phrases collide after v1 lowercase + NFC; do not silently pick a winner.
  assert.throws(() => yamlEnvelope('words:\n  Cafe\u0301 Noir: 3\n  café noir: 5'), /duplicate primary key/);
});

function v2Fixture() {
  const sentence = '😀 A café by the river.';
  const offset = sentence.indexOf('café');
  const doc = envelope([{
    ...word('café', '3'), context_sentence: sentence, book_id: bookA, chapter_index: 2, char_offset: offset
  }], [anchor(bookA, 2, 0, offset)]);
  doc.vocab[0].lookup_count = 7;
  doc.folders.push({ folder_id: 'shelf', name: '短篇', sort_order: 0, created_at: early });
  doc.book_meta.push({ book_id: bookA, folder_id: 'shelf', cover_cached: 1, last_opened_at: early, vocab_rate: 0.25 });
  doc.bookmarks.push({ bookmark_id: 'mark', book_id: bookA, chapter_id: 2, char_offset: offset, note: '记住😀', created_at: early });
  doc.reading_sessions.push({ id: 1, book_id: bookA, date_key: '2024-02-29', duration_sec: 11, chars_read: 250 });
  doc.vocab_events.push({ id: 1, word_key: 'café', old_rating: null, new_rating: '3', book_id: null, created_at: early });
  return doc;
}

test('JSON v2 explicitly rejects format_version: 1 and defaults omitted optional extensions', () => {
  const full = v2Fixture();
  assert.equal(full.vocab[0].char_offset, 5);
  assert.equal(full.bookmarks[0].char_offset, 5);
  assert.deepEqual(parseNativeSync(serializeNativeSync(full)), full);
  const { lookup_count: _, ...vocabWithoutCount } = full.vocab[0];
  const minimalWire = {
    format_version: 2,
    exported_at: full.exported_at,
    source_platform: full.source_platform,
    vocab: [vocabWithoutCount],
    reading_progress: full.reading_progress
  };
  const parsed = parseNativeSync(JSON.stringify(minimalWire));
  assert.equal(parsed.vocab[0].lookup_count, 0);
  assert.deepEqual(parsed.folders, []);
  assert.deepEqual(parsed.book_meta, []);
  assert.deepEqual(parsed.vocab_events, []);
  assert.deepEqual(parsed.reading_sessions, []);
  assert.deepEqual(parsed.bookmarks, []);

  const v1 = { ...minimalWire, format_version: 1 };
  const rejectMsg = /仅支持 WordDrizzle JSON v2 格式，不再兼容旧版 v1。/;
  assert.throws(() => validateNativeSync(v1), rejectMsg);
  assert.throws(() => parseNativeSync(JSON.stringify(v1)), rejectMsg);
  assert.throws(() => mergeNativeSync(full, JSON.stringify(v1)), rejectMsg);
  assert.throws(() => restoreNativeSync(v1 as unknown as NativeSyncDocument), rejectMsg);
});

test('v2 merges newer metadata, keeps local ties, never downgrades lookup totals or loses omitted tables', () => {
  const local = v2Fixture();
  const original = structuredClone(local);
  const incoming = v2Fixture();
  incoming.source_platform = 'ios9-native';
  incoming.vocab[0].lookup_count = 11;
  incoming.folders[0].name = 'rename';
  incoming.book_meta[0] = { book_id: bookA, folder_id: null, cover_cached: 0, last_opened_at: later, vocab_rate: null };
  incoming.bookmarks[0].created_at = early - 1;
  incoming.bookmarks[0].note = null;
  incoming.bookmarks.push({ ...incoming.bookmarks[0], bookmark_id: 'new' });
  const { merged, conflicts, backup } = mergeNativeSync(local, serializeNativeSync(incoming));
  assert.ok(merged.format_version === 2 && backup.format_version === 2);
  assert.equal(merged.source_platform, 'web');
  assert.equal(merged.vocab[0].lookup_count, 11);
  assert.deepEqual(merged.folders, local.folders);
  assert.deepEqual(merged.book_meta, incoming.book_meta);
  assert.deepEqual(merged.bookmarks, [...local.bookmarks, incoming.bookmarks[1]]);
  assert.deepEqual(conflicts.map(c => [c.table, c.reason, c.winner]), [
    ['folders', 'same-timestamp', 'local'], ['book_meta', 'newer-incoming', 'incoming'],
    ['bookmarks', 'newer-local', 'local']
  ]);
  assert.ok(Object.isFrozen(backup.folders) && Object.isFrozen(backup.bookmarks[0]));
  merged.bookmarks[0].note = 'different';
  assert.deepEqual(restoreNativeSync(backup), original);
  assert.deepEqual(local, original);
  const { lookup_count: _, ...vocabWithoutCount } = local.vocab[0];
  const minimalUpdate = JSON.stringify({
    format_version: 2,
    exported_at: local.exported_at,
    source_platform: local.source_platform,
    vocab: [{ ...vocabWithoutCount, rating: '5', updated_at: later }],
    reading_progress: local.reading_progress
  });
  const updated = mergeNativeSync(merged, minimalUpdate).merged;
  assert.deepEqual(updated, { ...merged, vocab: [{ ...local.vocab[0], rating: '5', updated_at: later, lookup_count: 11 }] });
});

test('v2 history preserves same-device repeats and remaps cross-device collisions exactly once', () => {
  const local = v2Fixture(), remote = v2Fixture();
  const session = local.reading_sessions[0];
  remote.reading_sessions = [
    { ...session, id: 10 }, { ...session, duration_sec: 13 }, { ...session, id: 2 }
  ];
  remote.vocab_events[0].new_rating = 'i';
  const merged = mergeNativeSync(local, remote).merged;
  assert.ok(merged.format_version === 2);
  assert.deepEqual(merged.reading_sessions, [session, { ...session, id: 10 }, { ...session, id: 11, duration_sec: 13 }]);
  assert.deepEqual(merged.vocab_events, [...local.vocab_events, { ...remote.vocab_events[0], id: 2 }]);
  assert.deepEqual(mergeNativeSync(merged, remote).merged, merged);
  assert.deepEqual(mergeNativeSync(merged, local).merged, merged);
  remote.vocab_events.push({ ...remote.vocab_events[0], id: Number.MAX_SAFE_INTEGER });
  assert.throws(() => mergeNativeSync(local, remote), /history.id/);
  assert.deepEqual(local, v2Fixture());
});

test('v2 rejects malformed, duplicated or unsafe extensions atomically without reading getters', () => {
  const doc = v2Fixture();
  const bad = [
    { folders: null }, { folders: [{ ...doc.folders[0], name: '  ' }] },
    { book_meta: [{ ...doc.book_meta[0], cover_cached: true }] },
    { book_meta: [{ ...doc.book_meta[0], vocab_rate: 1.01 }] },
    { vocab: [{ ...doc.vocab[0], lookup_count: -1 }] },
    { bookmarks: [{ ...doc.bookmarks[0], chapter_id: '2' }] },
    { bookmarks: [{ ...doc.bookmarks[0], note: '\ud800' }] },
    { vocab_events: [{ ...doc.vocab_events[0], old_rating: 3 }] },
    { vocab_events: [{ ...doc.vocab_events[0], id: 0 }] },
    { reading_sessions: [{ ...doc.reading_sessions[0], date_key: '2025-02-29' }] },
    { reading_sessions: [{ ...doc.reading_sessions[0], duration_sec: 0.5 }] },
    { reading_sessions: [{ ...doc.reading_sessions[0], extra: true }] }
  ];
  for (const patch of bad) assert.throws(() => mergeNativeSync(doc, JSON.stringify({ ...doc, ...patch })));
  for (const key of ['folders', 'book_meta', 'bookmarks', 'vocab_events', 'reading_sessions'] as const) {
    assert.throws(() => validateNativeSync({ ...doc, [key]: [...doc[key], ...doc[key]] }), /duplicate primary/);
  }
  assert.throws(() => parseNativeSync(serializeNativeSync(doc).replace('"folders":', '"fold\\u0065rs": [], "folders":')), /duplicate object/);
  let touched = false;
  assert.throws(() => validateNativeSync({ ...doc, get bookmarks() { touched = true; return []; } }));
  assert.equal(touched, false);
  assert.deepEqual(doc, v2Fixture());
});


test('optional title survives either winner without changing backup', () => {
  const a = envelope([{...word('tea','2'),book_title:'茶'}]);
  const b = envelope([word('tea','5',later)]);
  for (const [x,y] of [[a,b],[b,a]]) {
    const result = mergeNativeSync(x,y);
    assert.equal(result.merged.vocab[0].book_title,'茶');
    assert.equal(result.backup.vocab[0].book_title,x.vocab[0].book_title);
  }
  for (const title of ['a\0b','\ud800',42]) assert.throws(()=>envelope([{...word('tea','2'),book_title:title}]));
});
