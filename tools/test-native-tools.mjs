import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { sampleBook } from './fixture.mjs';

const root = fileURLToPath(new URL('..', import.meta.url));
const canonical = join(root, 'tools/prepare-native-db.mjs');
const wrapper = join(root, 'scripts/prepare-native-db.mjs');
const baseline = process.argv[2] ? resolve(process.argv[2], 'scripts/prepare-native-db.mjs') : null;
const scratch = mkdtempSync(join(tmpdir(), 'wd-offline-tools-'));
const file = name => join(scratch, name);
function run(cli, args) {
  return JSON.parse(execFileSync(process.execPath, [cli, ...args], {
    cwd: scratch, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
  }));
}
function inspect(path, queries) {
  const db = new DatabaseSync(path, { readOnly: true });
  try {
    assert.equal(db.prepare('PRAGMA integrity_check').get().integrity_check, 'ok');
    return queries.map(query => db.prepare(query).all());
  } finally { db.close(); }
}

try {
  writeFileSync(file('sample.epub'), await sampleBook());
  writeFileSync(file('tiny.json'), JSON.stringify([
    { headword: 'dog', lemma: 'dog', freq_rank: 54, brief_zh: '狗', detail_json: '{}' },
  ]));
  // Only synthetic dictionary/frequency data; no production wordbook or database.
  const entries = [['dog', '狗'], ['river', '河流']];
  let offset = 0;
  const records = [], definitions = [];
  for (const [word, definition] of entries) {
    const bytes = Buffer.from(definition), range = Buffer.alloc(8);
    range.writeUInt32BE(offset);
    range.writeUInt32BE(bytes.length, 4);
    records.push(Buffer.from(word + '\0'), range);
    definitions.push(bytes);
    offset += bytes.length;
  }
  writeFileSync(file('words.idx'), Buffer.concat(records));
  writeFileSync(file('words.dict'), Buffer.concat(definitions));
  writeFileSync(file('ranks.json'), JSON.stringify([{ headword: 'dog', lemma: 'dog', freq_rank: 42 }]));
  const rows = [], stats = [], dictionaries = [];
  const candidates = [canonical, ...(baseline ? [baseline] : []), ...(existsSync(wrapper) ? [wrapper] : [])];
  for (const [index, cli] of candidates.entries()) {
    const output = file('book-' + index + '.sqlite');
    const state = file('state-' + index + '.sqlite');
    const dict = file('dictionary-' + index + '.sqlite');
    const opts = ['--epub', file('sample.epub'), '--dict', file('tiny.json'),
      '--content', output, '--state', state];
    const result = run(cli, opts);
    stats.push(result);
    rows.push(inspect(output, [
      'SELECT * FROM meta ORDER BY key',
      'SELECT * FROM chapters ORDER BY chapter_index',
      'SELECT * FROM paragraphs ORDER BY chapter_index, para_index',
      'SELECT * FROM dictionary ORDER BY headword',
    ]));
    assert.equal(result.chapters, 2);
    assert.equal(result.dictionary, 1);
    assert.match(result.bookId, /^[a-f0-9]{64}$/);
    assert.equal(rows.at(-1)[1][0].title, 'Morning');
    assert.equal(rows.at(-1)[1][1].title, 'Evening');
    assert.equal(rows.at(-1)[3][0].freq_rank, 54);
    // Rebuilding content must preserve an already-existing *test* state byte-for-byte.
    const db = new DatabaseSync(state);
    db.prepare('INSERT INTO vocab (word_key,rating,updated_at) VALUES (?,?,?)').run('canary', '3', 1);
    db.close();
    const before = readFileSync(state);
    run(cli, opts);
    assert.deepEqual(readFileSync(state), before);
    const counts = run(cli, ['--idx', file('words.idx'), '--dict', file('words.dict'),
      '--dictionary', dict, '--frequency', file('ranks.json')]);
    assert.equal(counts.entries, 2);
    dictionaries.push(inspect(dict, ['SELECT * FROM dictionary ORDER BY headword']));
    assert.equal(dictionaries.at(-1)[0][0].freq_rank, 42);
    assert.equal(dictionaries.at(-1)[0][0].brief_zh, '狗');
    assert.deepEqual(readFileSync(state), before);
  }
  for (const [index, row] of rows.entries()) {
    assert.deepEqual(row, rows[0]);
    assert.deepEqual(stats[index], stats[0]);
    assert.deepEqual(dictionaries[index], dictionaries[0]);
  }
  console.log('Native tools: EPUB identity, chapters, paragraph offsets, dictionary, frequency, and preserved synthetic state PASS (' +
    ['canonical', ...(baseline ? ['historic'] : []), ...(existsSync(wrapper) ? ['wrapper'] : [])].join(' + ') + ')');
} finally { rmSync(scratch, { recursive: true, force: true }); }
