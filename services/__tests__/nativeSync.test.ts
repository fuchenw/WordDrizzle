import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { test, type TestContext } from 'node:test';
import { fileURLToPath } from 'node:url';
import JSZip from 'jszip';
import {
  mergeNativeSync, normalizeWordKey, parseNativeSync, restoreNativeSync,
  serializeNativeSync, validateNativeSync, type NativeSyncDocument
} from '../nativeSync';

const cli = fileURLToPath(new URL('../../scripts/prepare-native-db.mjs', import.meta.url));
const paragraph = 'Hi 😀 世界.';
const second = 'Tea & toast.';
const early = 1_760_000_001_000;
const later = early + 1_000;
const bookA = 'a'.repeat(64);
const bookB = 'b'.repeat(64);

function sandbox(t: TestContext) {
  const root = mkdtempSync(join(tmpdir(), 'worddrizzle-native-test-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return (name: string) => join(root, name);
}

function withDb<T>(path: string, operation: (db: DatabaseSync) => T, readOnly = false): T {
  const db = new DatabaseSync(path, { readOnly });
  try {
    return operation(db);
  } finally {
    db.close();
  }
}

function run(path: ReturnType<typeof sandbox>, flags: string[], name = 'content.sqlite') {
  return execFileSync(process.execPath, [cli, ...flags, '--content', path(name), '--state', path('user_state.sqlite')], {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe']
  });
}

async function writeEpub(path: string, changed = false, wrapped = false) {
  const zip = new JSZip();
  const date = new Date('2020-01-01T00:00:00Z');
  const file = (name: string, text: string) => zip.file(name, text, { date });
  file('mimetype', 'application/epub+zip');
  file('META-INF/container.xml', `<?xml version="1.0"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="book/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>`);
  file('book/content.opf', `<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
    <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:identifier id="id">test-native</dc:identifier><dc:title>Synthetic Walk</dc:title><dc:creator>Test Author</dc:creator>
    </metadata>
    <manifest>
      <item id="late" href="late.xhtml" media-type="application/xhtml+xml"/>
      <item id="first" href="opening.xhtml" media-type="application/xhtml+xml"/>
    </manifest>
    <spine><itemref idref="first"/><itemref idref="late"/></spine>
  </package>`);
  const opening = wrapped ? '<span>Hi</span>   😀   <ruby>世界<rt>Ignored gloss</rt></ruby>.' : paragraph;
  const page = (title: string, body: string) =>
    `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>${title}</title></head><body>${body}</body></html>`;
  file('book/opening.xhtml', page('Morning',
    `<p>${opening}</p><script>NOT_BOOK_TEXT</script><style>NOT_BOOK_STYLE</style><p>Tea &amp; ${changed ? 'fruit.' : 'toast.'}</p>`));
  file('book/late.xhtml', page('Evening', '<p>A dog returns home.</p>'));
  writeFileSync(path, await zip.generateAsync({ type: 'nodebuffer', compression: wrapped ? 'STORE' : 'DEFLATE' }));
}

const miniDictionary = [
  { headword: 'tea', lemma: 'tea', freq_rank: 123, brief_zh: '茶', detail_json: '{"example":"drink tea"}' },
  { headword: 'dog', lemma: 'dog', freq_rank: 54, brief_zh: '狗', detail_json: '{}' }
];

test('EPUB and dictionary CLI preserves ordered plain text, UTF-16 anchors and indexed lookup', async t => {
  const path = sandbox(t);
  await writeEpub(path('demo.epub'));
  writeFileSync(path('tiny.json'), JSON.stringify(miniDictionary));
  run(path, ['--epub', path('demo.epub'), '--dict', path('tiny.json')]);

  withDb(path('content.sqlite'), db => {
    const rows = db.prepare('SELECT key, value FROM meta').all();
    const meta = Object.fromEntries(rows.map(({ key, value }) => [key as string, value]));
    assert.match(String(meta.book_id), /^[a-f0-9]{64}$/);
    assert.equal(meta.schema_version, '1');
    assert.equal(meta.title, 'Synthetic Walk');
    assert.equal(meta.author, 'Test Author');
    assert.deepEqual(db.prepare('SELECT * FROM chapters ORDER BY chapter_index').all().map(row => ({ ...row })), [
      { chapter_index: 0, title: 'Morning', char_count: [paragraph, second].join('\n').length },
      { chapter_index: 1, title: 'Evening', char_count: 'A dog returns home.'.length }
    ]);
    assert.deepEqual(db.prepare('SELECT * FROM paragraphs ORDER BY chapter_index, para_index').all().map(row => ({ ...row })), [
      { chapter_index: 0, para_index: 0, char_offset: 0, text: paragraph },
      { chapter_index: 0, para_index: 1, char_offset: paragraph.length + 1, text: second },
      { chapter_index: 1, para_index: 0, char_offset: 0, text: 'A dog returns home.' }
    ]);
    const dictionarySql = 'SELECT lemma, freq_rank, brief_zh, detail_json FROM dictionary WHERE headword = ?';
    const tea = db.prepare(dictionarySql).get('tea');
    assert.deepEqual({ ...tea }, {
      lemma: 'tea', freq_rank: 123, brief_zh: '茶', detail_json: '{"example":"drink tea"}'
    });
    assert.equal(db.prepare(dictionarySql).get('missing'), undefined);
    const queryPlan = db.prepare('EXPLAIN QUERY PLAN ' + dictionarySql).all('tea');
    assert.ok(queryPlan.some(row => /SEARCH\b.*headword/i.test(String(row.detail))), JSON.stringify(queryPlan));
    assert.equal(db.prepare('PRAGMA integrity_check').get()?.integrity_check, 'ok');
    assert.equal(db.prepare("SELECT name FROM sqlite_master WHERE name = 'vocab'").get(), undefined);
    assert.throws(() => db.exec("UPDATE meta SET value = 'bad' WHERE key = 'title'"), /read.?only/i);
  }, true);

  withDb(path('user_state.sqlite'), db => {
    assert.equal(db.prepare('SELECT count(*) n FROM vocab').get()?.n, 0);
    assert.equal(db.prepare('SELECT count(*) n FROM reading_progress').get()?.n, 0);
    assert.equal(db.prepare("SELECT name FROM sqlite_master WHERE name = 'dictionary'").get(), undefined);
  });
});

test('content identity is insensitive to source rename, repack and normalized markup', async t => {
  const path = sandbox(t);
  await writeEpub(path('synth.epub'));
  await writeEpub(path('repacked.epub'), false, true);
  await writeEpub(path('changed.epub'), true);
  writeFileSync(path('tiny.json'), JSON.stringify(miniDictionary));
  run(path, ['--epub', path('synth.epub')], 'first.sqlite');
  run(path, ['--epub', path('repacked.epub'), '--dict', path('tiny.json')], 'second.sqlite');
  run(path, ['--epub', path('changed.epub')], 'changed.sqlite');

  const bookId = (file: string) => withDb(path(file), db =>
    db.prepare("SELECT value FROM meta WHERE key = 'book_id'").get()?.value, true);
  const first = bookId('first.sqlite');
  assert.match(String(first), /^[a-f0-9]{64}$/);
  assert.equal(bookId('second.sqlite'), first);
  assert.notEqual(bookId('changed.sqlite'), first);
});

test('existing learning state survives both successful content replacement and failed conversion', async t => {
  const path = sandbox(t);
  run(path, ['--sample']);
  withDb(path('user_state.sqlite'), db => {
    db.prepare('INSERT INTO vocab VALUES (?, ?, ?, ?, ?, ?, ?)').run('tea', 'w', 'Synthetic context.', bookA, 0, 3, early);
    db.prepare('INSERT INTO reading_progress VALUES (?, ?, ?, ?, ?)').run(bookA, 2, 4, 17, early);
  });
  const before = readFileSync(path('user_state.sqlite'));
  assert.throws(() => run(path, ['--sample'], 'user_state.sqlite'));
  assert.deepEqual(readFileSync(path('user_state.sqlite')), before);

  await writeEpub(path('demo.epub'));
  run(path, ['--epub', path('demo.epub')]);
  assert.deepEqual(readFileSync(path('user_state.sqlite')), before);
  const content = readFileSync(path('content.sqlite'));
  writeFileSync(path('broken.epub'), 'not a zip');
  writeFileSync(path('malformed-dict.json'), '{"unexpected":true}');
  assert.throws(() => run(path, ['--epub', path('broken.epub')]));
  assert.throws(() => run(path, ['--epub', path('demo.epub'), '--dict', path('malformed-dict.json')]));
  assert.deepEqual(readFileSync(path('content.sqlite')), content);
  assert.deepEqual(readFileSync(path('user_state.sqlite')), before);

  withDb(path('user_state.sqlite'), db => {
    assert.equal(db.prepare('SELECT rating FROM vocab WHERE word_key = ?').get('tea')?.rating, 'w');
    assert.deepEqual({ ...db.prepare('SELECT * FROM reading_progress WHERE book_id = ?').get(bookA) }, {
      book_id: bookA, chapter_index: 2, para_index: 4, char_offset: 17, updated_at: early
    });
  });
});

const stamp = '2025-10-09T08:53:21.000Z';
const bookC = 'c'.repeat(64);
const bookD = 'd'.repeat(64);

function word(word_key: string, rating: string, updated_at = early) {
  return { word_key, rating, context_sentence: null, book_id: null, chapter_index: null, char_offset: null, updated_at };
}
function anchor(book_id: string, chapter_index: number, para_index: number, char_offset: number, updated_at = early) {
  return { book_id, chapter_index, para_index, char_offset, updated_at };
}
function envelope(vocab: unknown[] = [], reading_progress: unknown[] = []): NativeSyncDocument {
  return validateNativeSync({ format_version: 1, exported_at: stamp, source_platform: 'web', vocab, reading_progress });
}

test('JSON v1 round-trips Unicode, UTC metadata and anchored/standalone entries without mutable aliases', () => {
  const anchored = {
    ...word(normalizeWordKey('  CAFE\u0301 '), '5'), context_sentence: paragraph, book_id: bookA, chapter_index: 0, char_offset: 3
  };
  const raw = { format_version: 1, exported_at: stamp, source_platform: 'ios9-native',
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

test('JSON v1 merges by key and updated_at; newer wins, ties preserve local, omissions do not delete', () => {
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

test('malformed JSON v1 fails closed without altering local progress', () => {
  const local = envelope([word('valid', '3')], [anchor(bookA, 0, 1, 0)]);
  const snapshot = structuredClone(local);
  const invalid = [
    null,
    { ...local, format_version: 2 },
    { ...local, format_version: '1' },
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
  const duplicateVersion = validJson.replace('"format_version":', '"format_version": 1, "format_version":');
  const duplicateRating = validJson.replace('"rating":', () =>
    '"rati\\u006eg": "5", "rating":');
  assert.throws(() => parseNativeSync(duplicateVersion));
  assert.throws(() => parseNativeSync(duplicateRating));
  assert.throws(() => parseNativeSync('{"format_version":1,'));
  assert.throws(() => mergeNativeSync(local, 'broken'));
  assert.deepEqual(local, snapshot);
});
