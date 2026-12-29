import { createHash } from 'node:crypto';
import {
  closeSync, lstatSync, mkdirSync, mkdtempSync, openSync, readFileSync, readSync, realpathSync, renameSync, rmSync, statSync,
} from 'node:fs';
import { basename, dirname, extname, join, posix, relative, resolve, sep } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { Readable } from 'node:stream';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { inflateSync } from 'node:zlib';
import JSZip from 'jszip';
// Pinned independent tool dependency; no native modules.
import { DOMParser } from '@xmldom/xmldom';
import { sampleBook } from './fixture.mjs';

const ROOT = realpathSync(fileURLToPath(new URL('..', import.meta.url)));
const VERSION = 1;
const CONTENT_ID = 0x57444354; // WDCT
const STATE_ID = 0x57445354; // WDST
const DICTIONARY_ID = 0x57444449; // WDDI
const MAX_ARCHIVE = 128 * 1024 * 1024;
const MAX_XML = 16 * 1024 * 1024;
const MAX_DICTIONARY = 2 ** 32;
const MAX_DEFINITION = 8 * 1024 * 1024;
const PRIVATE_DIRS = new Set(['local_private', 'runtime', 'data', 'public']);
const BLOCK = /^(p|div|li|h[1-6]|br|blockquote|tr|section|pre|article|aside|dt|dd|figcaption|hr)$/;
const SKIP = /^(script|style|rt|rp|svg|iframe|object|noscript|audio|video|template)$/;
const contentDdl = `
  CREATE TABLE meta (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
  CREATE TABLE chapters (
    chapter_index INTEGER PRIMARY KEY, title TEXT NOT NULL, char_count INTEGER NOT NULL);
  CREATE TABLE paragraphs (
    chapter_index INTEGER NOT NULL REFERENCES chapters(chapter_index),
    para_index INTEGER NOT NULL, char_offset INTEGER NOT NULL, text TEXT NOT NULL,
    PRIMARY KEY (chapter_index, para_index));
  CREATE UNIQUE INDEX paragraph_offset ON paragraphs(chapter_index, char_offset);
  CREATE TABLE dictionary (
    headword TEXT PRIMARY KEY NOT NULL, lemma TEXT NOT NULL, freq_rank INTEGER,
    brief_zh TEXT NOT NULL, detail_json TEXT NOT NULL);
  CREATE INDEX dictionary_lemma ON dictionary(lemma);
`;
const bookIdCheck = "length(book_id) = 64 AND book_id NOT GLOB '*[^0-9a-f]*'";
const updatedCheck = "typeof(updated_at) = 'integer' AND updated_at BETWEEN 0 AND 9007199254740991";
const stateDdl = `
  CREATE TABLE IF NOT EXISTS vocab (
    word_key TEXT PRIMARY KEY NOT NULL, rating TEXT NOT NULL CHECK(rating IN ('1','2','3','4','5','w','i')),
    context_sentence TEXT, book_id TEXT, chapter_index INTEGER, char_offset INTEGER,
    updated_at INTEGER NOT NULL CHECK(${updatedCheck}),
    CHECK ((book_id IS NULL AND chapter_index IS NULL AND char_offset IS NULL)
      OR (book_id IS NOT NULL AND ${bookIdCheck}
        AND typeof(chapter_index) = 'integer' AND chapter_index >= 0
        AND typeof(char_offset) = 'integer' AND char_offset >= 0)));
  CREATE TABLE IF NOT EXISTS reading_progress (
    book_id TEXT PRIMARY KEY NOT NULL CHECK(${bookIdCheck}),
    chapter_index INTEGER NOT NULL CHECK(typeof(chapter_index) = 'integer' AND chapter_index >= 0),
    para_index INTEGER NOT NULL CHECK(typeof(para_index) = 'integer' AND para_index >= 0),
    char_offset INTEGER NOT NULL CHECK(typeof(char_offset) = 'integer' AND char_offset >= 0),
    updated_at INTEGER NOT NULL CHECK(${updatedCheck}));
`;
const stateColumns = {
  vocab: ['word_key:TEXT:1', 'rating:TEXT:0', 'context_sentence:TEXT:0', 'book_id:TEXT:0',
    'chapter_index:INTEGER:0', 'char_offset:INTEGER:0', 'updated_at:INTEGER:0'],
  reading_progress: ['book_id:TEXT:1', 'chapter_index:INTEGER:0', 'para_index:INTEGER:0',
    'char_offset:INTEGER:0', 'updated_at:INTEGER:0'],
};

function assertPermitted(path) {
  const within = relative(ROOT, path).toLowerCase();
  if (PRIVATE_DIRS.has(within.split(sep)[0]) || within === join('dist-ipad', 'worddrizzle.html')) {
    throw new Error('Protected WordDrizzle path');
  }
}

function inputFile(path, extension, limit) {
  const lexical = resolve(path);
  assertPermitted(lexical);
  const physical = realpathSync(lexical);
  assertPermitted(physical);
  // NTFS identifiers may exceed Number.MAX_SAFE_INTEGER. Keep exact file
  // identities for alias checks, even for small inputs.
  const stats = statSync(physical, { bigint: true });
  if (extname(physical).toLowerCase() !== extension || !stats.isFile() || stats.size > limit) {
    throw new Error('Invalid or oversized ' + extension + ' input');
  }
  return { path: physical, stats };
}

function destination(path) {
  const lexical = resolve(path);
  assertPermitted(lexical);
  const physical = join(realpathSync(dirname(lexical)), basename(lexical));
  assertPermitted(physical);
  if (extname(physical).toLowerCase() !== '.sqlite') throw new Error('Expected a .sqlite destination');
  const stats = lstatSync(physical, { throwIfNoEntry: false, bigint: true });
  if (stats && (!stats.isFile() || stats.nlink > 1)) throw new Error('Destination must be a regular file without aliases');
  return { path: physical, stats };
}

function rejectAliases(files) {
  for (let i = 0; i < files.length; i++) {
    for (let j = i + 1; j < files.length; j++) {
      const a = files[i], b = files[j];
      const compare = p => process.platform === 'win32' ? p.toLowerCase() : p;
      if (compare(a.path) === compare(b.path) ||
          (a.stats && b.stats && a.stats.ino !== 0n && a.stats.ino === b.stats.ino && a.stats.dev === b.stats.dev)) {
        throw new Error('Input and output paths must be distinct');
      }
    }
  }
}

function inspectState(db) {
  const { application_id } = db.prepare('PRAGMA application_id').get();
  const { user_version } = db.prepare('PRAGMA user_version').get();
  if (![0, STATE_ID].includes(application_id) || ![0, VERSION].includes(user_version)) {
    throw new Error('Unsupported user-state database');
  }
  const tables = db.prepare("SELECT name, type FROM sqlite_master WHERE type IN ('table','view') AND name NOT GLOB 'sqlite_*'").all();
  for (const { name, type } of tables) {
    if (type !== 'table' || !Object.hasOwn(stateColumns, name)) throw new Error('Unrecognized user-state table');
    const columns = db.prepare('PRAGMA table_info(' + name + ')').all()
      .map(col => col.name + ':' + col.type.toUpperCase() + ':' + col.pk);
    if (columns.join('|') !== stateColumns[name].join('|')) throw new Error('Incompatible user-state columns');
  }
  return application_id === STATE_ID && user_version === VERSION && tables.length === 2;
}

function verifyExistingState(file) {
  if (!file.stats) return false;
  const db = new DatabaseSync(file.path, { readOnly: true });
  try { return inspectState(db); } finally { db.close(); }
}

function verifyReplaceable(file, expectedId = CONTENT_ID) {
  const kind = expectedId === CONTENT_ID ? 'content' : 'dictionary';
  if (['-journal', '-wal', '-shm'].some(suffix => lstatSync(file.path + suffix, { throwIfNoEntry: false }))) {
    throw new Error('Close the existing ' + kind + ' database before replacing it');
  }
  if (!file.stats) return;
  const db = new DatabaseSync(file.path, { readOnly: true });
  try {
    const { application_id } = db.prepare('PRAGMA application_id').get();
    const { user_version } = db.prepare('PRAGMA user_version').get();
    if (application_id !== expectedId || user_version !== VERSION) {
      throw new Error('Refusing to replace an unrecognized ' + kind + ' database');
    }
  } finally { db.close(); }
}

function transaction(db, work) {
  db.exec('BEGIN IMMEDIATE');
  try {
    const result = work();
    db.exec('COMMIT');
    return result;
  } catch (error) {
    db.exec('ROLLBACK');
    throw error;
  }
}

export function initUserState(path) {
  const file = destination(path);
  // An initialized v1 state database is not rewritten, even at the header level.
  if (verifyExistingState(file)) return;
  const db = new DatabaseSync(file.path);
  try {
    transaction(db, () => {
      if (inspectState(db)) return;
      db.exec(stateDdl);
      db.exec('PRAGMA application_id = ' + STATE_ID + '; PRAGMA user_version = ' + VERSION);
    });
  } finally { db.close(); }
}

const keyFor = word => word.normalize('NFC').trim().toLowerCase().normalize('NFC');
const textFor = text => text.replace(/[\t\r\n\f \u00a0]+/g, ' ').trim().normalize('NFC');
const sampleDictionary = [
  { headword: 'dog', lemma: 'dog', freq_rank: 950, brief_zh: '狗' },
  { headword: 'dogs', lemma: 'dog', freq_rank: 950, brief_zh: '狗（复数）' },
  { headword: 'river', lemma: 'river', freq_rank: 1450, brief_zh: '河流' },
];
function dictionaryRows(entries) {
  if (!Array.isArray(entries)) throw new Error('Dictionary must be a JSON array');
  const seen = new Set();
  return entries.map(entry => {
    if (!entry || typeof entry !== 'object' || typeof entry.headword !== 'string') {
      throw new Error('Dictionary headword must be a string');
    }
    const head = keyFor(entry.headword);
    const lemma = entry.lemma == null ? head : typeof entry.lemma === 'string' && keyFor(entry.lemma);
    const rank = entry.freq_rank ?? null;
    const brief = entry.brief_zh ?? '';
    if (!head || !lemma || head.includes('\0') || lemma.includes('\0') || seen.has(head)) {
      throw new Error('Invalid or duplicate normalized dictionary headword');
    }
    if (rank !== null && (!Number.isSafeInteger(rank) || rank < 0)) throw new Error('Invalid frequency rank');
    if (typeof brief !== 'string' || brief.includes('\0')) throw new Error('Invalid brief_zh');
    const detail = typeof entry.detail_json === 'string' ? JSON.parse(entry.detail_json) : entry.detail_json ?? {};
    seen.add(head);
    return [head, lemma, rank, textFor(brief), JSON.stringify(detail)];
  });
}

function frequencyMap(file) {
  const result = new Map();
  if (!file) return result;
  const data = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(readFileSync(file.path)));
  if (!data || typeof data !== 'object') throw new Error('Expected a COCA rank object or array');
  const rows = Array.isArray(data) ? data : Object.entries(data).map(([headword, freq_rank]) => ({ headword, freq_rank }));
  for (const row of rows) {
    const word = typeof row?.headword === 'string' && keyFor(row.headword);
    const lemma = row?.lemma == null ? word : typeof row.lemma === 'string' && keyFor(row.lemma);
    if (!word || !lemma || !word.isWellFormed() || !lemma.isWellFormed() ||
        word.includes('\0') || lemma.includes('\0') || result.has(word) ||
        !Number.isSafeInteger(row.freq_rank) || row.freq_rank < 1) throw new Error('Invalid or duplicate COCA rank');
    result.set(word, { lemma, rank: row.freq_rank });
  }
  return result;
}

// Concise Bing appends (labels BNC/COCA) either as a note or after the last sense.
const rankNote = /[（(](?:[^()（）/]{0,80}?[ \t])?(-?\d+|-)?[ \t]*\/[ \t]*(-?\d+|-)?[ \t]*[）)]$/u;
const partOfSpeech = /^(?:(?:n|v|vt|vi|adj|adv|prep|conj|pron|art|int|num|aux|abbr|pl)\.\s*(?:[&＆]\s*)?)+/i;
function positiveRank(value) {
  const rank = Number(value);
  return Number.isSafeInteger(rank) && rank > 0 ? rank : null;
}

function starDictSummary(detail) {
  const first = detail.match(/^[^\r\n]{1,64}/u)[0].trim();
  // Preserve the original 64-code-point limit for legacy unformatted Chinese glosses.
  if (/\p{Script=Han}/u.test(detail) && !/[\r\n\p{P}]/u.test(detail)) return { brief: first, rank: null };

  let chinese, fallback, rank = null;
  for (const match of detail.matchAll(/[^\r\n]+/g)) {
    let line = match[0].trim();
    const note = line.match(rankNote);
    if (note && (!note.index || match.index + match[0].length === detail.length)) {
      rank ??= positiveRank(note[2]) ?? positiveRank(note[1]);
      line = line.slice(0, note.index).trim();
    }
    if (chinese || !line || /^(?:[*★☆]|\/|\[|【|［|\(|（)/u.test(line)) continue;
    const sense = line.replace(partOfSpeech, '').replace(/^[\s\p{P}]+/u, '').split(/[;；]/, 1)[0].trim();
    if (!sense) continue;
    // Limit by code points, not UTF-16 units; shorten long comma lists only.
    let brief = sense.match(/^.{1,16}/su)[0];
    if (/^.{13}/su.test(brief)) brief = brief.split(/[,，]/, 1)[0];
    brief = brief.replace(/[\s\p{P}]+$/u, '');
    if (!brief) continue;
    if (/\p{Script=Han}/u.test(sense)) chinese = brief;
    else fallback ??= brief;
  }
  return { brief: chinese ?? fallback ?? first, rank };
}

// Both dictionary formats use the WDDI v1 key, frequency, merge and replacement contract.
function dictionaryWriter(db, frequencies) {
  db.exec('PRAGMA application_id = ' + DICTIONARY_ID + '; PRAGMA user_version = ' + VERSION);
  db.exec('CREATE TABLE dictionary (headword TEXT PRIMARY KEY NOT NULL, lemma TEXT NOT NULL,' +
    ' freq_rank INTEGER, brief_zh TEXT NOT NULL, detail_text TEXT NOT NULL' +
    ' CHECK(length(CAST(detail_text AS BLOB)) <= ' + MAX_DEFINITION + '))');
  const insert = db.prepare('INSERT INTO dictionary VALUES (?, ?, ?, ?, ?) ON CONFLICT(headword) DO NOTHING');
  const append = db.prepare('UPDATE dictionary SET detail_text = detail_text || char(10) || ? WHERE headword = ?' +
    ' AND instr(char(10) || detail_text || char(10), char(10) || ? || char(10)) = 0');
  let entries = 0;
  return {
    add(word, detail, plain = detail) {
      const { brief, rank } = starDictSummary(plain);
      const frequency = frequencies.get(word);
      if (insert.run(word, frequency?.lemma ?? word, frequency?.rank ?? rank, brief, detail).changes) entries++;
      else append.run(detail, word, detail);
    },
    finish() {
      if (!entries) throw new Error('Empty dictionary');
      db.exec('CREATE INDEX dictionary_lemma ON dictionary(lemma); CREATE INDEX dictionary_freq ON dictionary(freq_rank)');
      return { entries };
    },
  };
}

// The desktop reader uses 32-bit StarDict byte ranges and UTF-8 text. Keep the
// compact index in memory, but never load a whole multi-hundred-MB .dict.
function importStarDict(writer, index, fd, fileSize) {
  const decode = new TextDecoder('utf-8', { fatal: true });
  let buffer = Buffer.allocUnsafe(64 * 1024);
  let bytesRequested = 0;
  for (let start = 0; start < index.length;) {
    const end = index.indexOf(0, start);
    if (end <= start || end - start > 1024 || end + 9 > index.length) throw new Error('Invalid StarDict index');
    const word = keyFor(decode.decode(index.subarray(start, end)));
    const offset = index.readUInt32BE(end + 1);
    const size = index.readUInt32BE(end + 5);
    start = end + 9;
    // A malformed index can reference a large definition over and over.
    bytesRequested += size;
    if (!word || !size || size > MAX_DEFINITION || offset + size > fileSize || bytesRequested > MAX_DICTIONARY) {
      throw new Error('Invalid StarDict entry or definition range');
    }
    if (size > buffer.length) buffer = Buffer.allocUnsafe(size);
    let read = 0;
    while (read < size) {
      const n = readSync(fd, buffer, read, size - read, offset + read);
      if (!n) throw new Error('Incomplete StarDict definition');
      read += n;
    }
    const detail = decode.decode(buffer.subarray(0, size)).replace(/\0$/, '').trim();
    if (!detail || detail.includes('\0')) throw new Error('Expected a plain-text StarDict definition');
    writer.add(word, detail);
  }
}

export function prepareStarDict({ idxPath, dictPath, dictionaryPath, frequencyPath } = {}) {
  if (!idxPath || !dictPath || !dictionaryPath) throw new Error('StarDict requires --idx, --dict and --dictionary');
  const idx = inputFile(idxPath, '.idx', 128 * 1024 * 1024);
  const dict = inputFile(dictPath, '.dict', MAX_DICTIONARY);
  return prepareDictionary(dict, dictionaryPath, frequencyPath, idx);
}

function prepareDictionary(dict, dictionaryPath, frequencyPath, idx) {
  const frequency = frequencyPath ? inputFile(frequencyPath, '.json', MAX_XML) : null;
  const target = destination(dictionaryPath);
  rejectAliases([idx, dict, frequency, target].filter(Boolean));
  verifyReplaceable(target, DICTIONARY_ID);
  const frequencies = frequencyMap(frequency);
  const scratch = mkdtempSync(join(dirname(target.path), '.worddrizzle-dict-'));
  try {
    const staged = join(scratch, 'dictionary.sqlite');
    const db = new DatabaseSync(staged);
    let result;
    try {
      const fd = openSync(dict.path, 'r');
      try {
        result = transaction(db, () => {
          const writer = dictionaryWriter(db, frequencies);
          if (idx) importStarDict(writer, readFileSync(idx.path), fd, Number(dict.stats.size));
          else importMdx(writer, fd, Number(dict.stats.size));
          return writer.finish();
        });
      } finally { closeSync(fd); }
    } finally { db.close(); }
    verifyReplaceable(destination(target.path), DICTIONARY_ID);
    renameSync(staged, target.path);
    return result;
  } finally { rmSync(scratch, { recursive: true, force: true }); }
}

// Plain MDX 1.2/2.0: read the two block directories, then walk the key and
// record streams in tandem. No whole-dictionary allocation or external resources.
const MAX_MDX_BLOCK = 32 * 1024 * 1024;
function mdxCheck(ok, field) {
  if (!ok) throw new Error('Invalid or unsupported MDX ' + field);
}

function adler32(bytes) {
  let a = 1, b = 0;
  for (let start = 0; start < bytes.length; start += 5552) {
    const end = Math.min(start + 5552, bytes.length);
    for (let i = start; i < end; i++) { a += bytes[i]; b += a; }
    a %= 65521; b %= 65521;
  }
  return b * 65536 + a;
}

function mdxBlock(bytes, size) {
  mdxCheck(bytes.length > 8 && size > 0 && size <= MAX_MDX_BLOCK, 'block size');
  const method = bytes.readUInt32LE(0), payload = bytes.subarray(8);
  mdxCheck(method === 0 || method === 2, 'compression (expected stored or zlib)');
  let raw = payload;
  if (method === 2) {
    const { buffer, engine } = inflateSync(payload, { maxOutputLength: size, info: true });
    mdxCheck(engine.bytesWritten === payload.length, 'compressed length');
    raw = buffer;
  }
  mdxCheck(raw.length === size && adler32(raw) === bytes.readUInt32BE(4), 'block checksum or length');
  return raw;
}

function mdxFormat(header) {
  const xml = new TextDecoder('utf-16le', { fatal: true }).decode(header).replace(/\0$/, '').trim();
  // Parse only quoted header attributes. Neither a DOM nor entity resolution
  // is needed to select the version, character width and charset.
  const start = /^<Dictionary\b/i.exec(xml);
  mdxCheck(start, 'dictionary header');
  const attrs = Object.create(null);
  const attr = /\s+([\w.:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/y;
  let pos = start[0].length;
  for (;;) {
    attr.lastIndex = pos;
    const match = attr.exec(xml);
    if (!match) break;
    const key = match[1].toLowerCase();
    mdxCheck(!Object.hasOwn(attrs, key), 'duplicate attribute');
    attrs[key] = (match[2] ?? match[3]).trim();
    pos = attr.lastIndex;
  }
  mdxCheck(/^\s*\/?>$/.test(xml.slice(pos)) && !xml.includes('\0'), 'header attributes');
  mdxCheck(/^(?:0|no|false)$/i.test(attrs.encrypted ?? '0'), 'encryption (unencrypted only)');
  const version = attrs.generatedbyengineversion ?? attrs.requiredengineversion;
  mdxCheck(version === '1.2' || version === '2.0', 'version (expected 1.2 or 2.0)');
  const charset = (attrs.encoding || 'UTF-8').toLowerCase().replace(/[-_]/g, '');
  const encodings = { utf8: 'utf-8', utf16: 'utf-16le', utf16le: 'utf-16le', big5: 'big5',
    gbk: 'gb18030', gb2312: 'gb18030', gb18030: 'gb18030' };
  mdxCheck(Object.hasOwn(encodings, charset), 'encoding');
  const decoder = new TextDecoder(encodings[charset], { fatal: true });
  return { v2: version === '2.0', width: version === '2.0' ? 8 : 4,
    unit: decoder.encoding === 'utf-16le' ? 2 : 1, decoder };
}

function mdxCursor(bytes, width) {
  let pos = 0;
  return {
    number(n = width) {
      mdxCheck(pos + n <= bytes.length, 'truncated number');
      const value = n === 8 ? Number(bytes.readBigUInt64BE(pos)) : bytes.readUIntBE(pos, n);
      mdxCheck(value <= MAX_DICTIONARY, 'count or offset');
      pos += n;
      return value;
    },
    boundary({ v2, unit }) {
      const size = this.number(v2 ? 2 : 1) * unit;
      mdxCheck(size <= 1024 && pos + size <= bytes.length, 'key boundary');
      pos += size;
      if (v2) mdxCheck(this.number(unit) === 0, 'key boundary terminator');
    },
    word({ decoder, unit }) {
      const start = pos;
      while (this.number(unit) !== 0) mdxCheck(pos - start <= 1024, 'key size');
      const word = keyFor(decoder.decode(bytes.subarray(start, pos - unit)));
      mdxCheck(word && !word.includes('\0'), 'headword');
      return word;
    },
    done() { mdxCheck(pos === bytes.length, 'trailing block data'); },
  };
}

// Keep the original HTML for the inert detail renderer, but derive the short
// interlinear gloss from visible text only. Never resolve MDX links or assets.
function mdxPlain(detail) {
  let skip = '', text = '';
  const tokens = /<\/?([a-z][\w:-]*)\b[^<>]*>|[^<]+|</gi;
  for (const match of detail.matchAll(tokens)) {
    const tag = match[1]?.toLowerCase();
    if (skip) {
      if (tag === skip && match[0][1] === '/') skip = '';
    } else if (!tag) text += match[0].slice(0, 65536 - text.length);
    else if (SKIP.test(tag) && match[0][1] !== '/' && !match[0].endsWith('/>')) skip = tag;
    else if (BLOCK.test(tag)) text += '\n';
    if (text.length >= 65536) break;
  }
  const entities = { amp: '&', quot: '"', apos: "'", lt: '<', gt: '>', nbsp: ' ' };
  return text.replace(/&(amp|quot|apos|lt|gt|nbsp|#(?:x[\da-f]{1,6}|\d{1,7}));/gi, (raw, name) => {
    name = name.toLowerCase();
    if (name[0] !== '#') return entities[name];
    const cp = name[1] === 'x' ? parseInt(name.slice(2), 16) : Number(name.slice(1));
    return cp > 0 && cp <= 0x10ffff && !(cp >= 0xd800 && cp <= 0xdfff) ? String.fromCodePoint(cp) : raw;
  }).trim();
}

function importMdx(writer, fd, fileSize) {
  function read(offset, size) {
    mdxCheck(size > 0 && size <= MAX_MDX_BLOCK && offset + size <= fileSize, 'file range');
    const bytes = Buffer.allocUnsafe(size);
    for (let n = 0; n < size;) {
      const count = readSync(fd, bytes, n, size - n, offset + n);
      mdxCheck(count, 'truncated file');
      n += count;
    }
    return bytes;
  }
  const size = read(0, 4).readUInt32BE();
  mdxCheck(size <= 1024 * 1024, 'header size');
  const header = read(4, size);
  mdxCheck(adler32(header) === read(size + 4, 4).readUInt32LE(), 'header checksum');
  const format = mdxFormat(header);
  const { width, decoder, v2 } = format;
  const preamble = read(size + 8, v2 ? 40 : 16);
  const keys = mdxCursor(preamble, width);
  const keyBlocks = keys.number(), entries = keys.number();
  const inflatedInfo = v2 ? keys.number() : 0, infoSize = keys.number(), keySize = keys.number();
  mdxCheck(entries > 0 && entries <= 10_000_000 && keyBlocks > 0 && keyBlocks <= Math.min(entries, 500_000), 'key counts');
  let pos = size + 8 + preamble.length;
  if (v2) {
    mdxCheck(adler32(preamble) === read(pos, 4).readUInt32BE(), 'key preamble checksum');
    pos += 4;
  }
  const info = read(pos, infoSize);
  const keyInfo = mdxCursor(v2 ? mdxBlock(info, inflatedInfo) : info, width);
  const keyStart = pos + infoSize;
  const recordStart = keyStart + keySize;
  const records = mdxCursor(read(recordStart, 4 * width), width);
  const recordBlocks = records.number(), count = records.number();
  const indexSize = records.number(), recordSize = records.number();
  mdxCheck(count === entries && recordBlocks > 0 && recordBlocks <= 500_000 &&
    indexSize === recordBlocks * 2 * width, 'record counts');
  const index = read(recordStart + 4 * width, indexSize);
  let recordPos = recordStart + 4 * width + indexSize;
  mdxCheck(recordPos + recordSize === fileSize, 'record section length');
  const recordInfo = mdxCursor(index, width);
  let total = 0, stored = 0;
  for (let i = 0; i < recordBlocks; i++) {
    const packed = recordInfo.number(), raw = recordInfo.number();
    mdxCheck(packed > 8 && packed <= MAX_MDX_BLOCK && raw > 0 && raw <= MAX_MDX_BLOCK, 'record block sizes');
    stored += packed; total += raw;
  }
  mdxCheck(stored === recordSize && total <= MAX_DICTIONARY, 'record totals');

  function* headwords() {
    let cursor = keyStart, seen = 0, decoded = 0;
    for (let i = 0; i < keyBlocks; i++) {
      const n = keyInfo.number();
      keyInfo.boundary(format);
      keyInfo.boundary(format);
      const packed = keyInfo.number(), raw = keyInfo.number();
      seen += n; decoded += raw;
      mdxCheck(n > 0 && seen <= entries && decoded <= MAX_ARCHIVE && cursor + packed <= recordStart, 'key block sizes');
      const data = mdxCursor(mdxBlock(read(cursor, packed), raw), width);
      for (let j = 0; j < n; j++) yield { offset: data.number(), word: data.word(format) };
      data.done();
      cursor += packed;
    }
    keyInfo.done();
    mdxCheck(cursor === recordStart && seen === entries, 'key totals');
  }

  // Offsets are absolute in the decompressed stream, not local to a block.
  // Assemble a split record before decoding (even if a Unicode scalar splits).
  const sizes = mdxCursor(index, width);
  let block = Buffer.alloc(0), blockPos = 0;
  function definition(length) {
    mdxCheck(length > 0 && length <= MAX_DEFINITION, 'definition range');
    const bytes = Buffer.allocUnsafe(length);
    for (let copied = 0; copied < length;) {
      if (blockPos === block.length) {
        const packed = sizes.number();
        block = mdxBlock(read(recordPos, packed), sizes.number());
        recordPos += packed;
        blockPos = 0;
      }
      const n = block.copy(bytes, copied, blockPos, blockPos + length - copied);
      blockPos += n; copied += n;
    }
    const detail = decoder.decode(bytes).replace(/\0$/, '').trim();
    mdxCheck(detail && !detail.includes('\0') && Buffer.byteLength(detail) <= MAX_DEFINITION, 'definition text');
    return detail;
  }
  const stream = headwords();
  let current = stream.next().value;
  mdxCheck(current?.offset === 0, 'first record offset');
  while (current) {
    const next = stream.next().value;
    const end = next?.offset ?? total;
    mdxCheck(end <= total && end > current.offset, 'record offset order');
    const detail = definition(end - current.offset);
    writer.add(current.word, detail, mdxPlain(detail) || current.word);
    current = next;
  }
  sizes.done();
}

export function prepareMdx({ mdxPath, dictionaryPath, frequencyPath } = {}) {
  if (!mdxPath) throw new Error('MDX requires --mdx <file.mdx>');
  const input = inputFile(mdxPath, '.mdx', MAX_DICTIONARY);
  if (dictionaryPath == null) {
    const stem = basename(mdxPath, extname(mdxPath));
    mdxCheck(stem && !stem.startsWith('.') && !/[\\/\p{Cc}]/u.test(stem), 'output name');
    dictionaryPath = join('dictionaries', stem + '.sqlite');
  }
  const dir = dirname(resolve(dictionaryPath));
  if (basename(dir) === 'dictionaries') {
    assertPermitted(dir);
    assertPermitted(realpathSync(dirname(dir)));
    if (!lstatSync(dir, { throwIfNoEntry: false })) mkdirSync(dir);
    mdxCheck(lstatSync(dir).isDirectory(), 'output directory');
  }
  return prepareDictionary(input, dictionaryPath, frequencyPath);
}

function archivePath(base, raw) {
  const href = decodeURIComponent(raw.trim().split(/[?#]/)[0]);
  if (!href || /^[a-z][a-z0-9+.-]*:|^\/|[\\\0]/i.test(href)) throw new Error('Invalid EPUB archive path');
  const path = posix.normalize(posix.join(posix.dirname(base), href));
  if (path === '..' || path.startsWith('../')) throw new Error('EPUB path leaves the archive root');
  return path;
}

function child(node, name) {
  for (let el = node.firstChild; el; el = el.nextSibling) {
    if (el.nodeType === 1 && el.localName === name) return el;
  }
  return null;
}

function parseXml(raw, name) {
  // Strip simple standalone declarations; custom DTDs and XML entities are not input data.
  const xml = raw.replace(/<!DOCTYPE(?:[^<>"'[\]]|"[^"]*"|'[^']*')*>/gi, '')
    .replace(/&nbsp;/g, '&#160;');
  if (/<!DOCTYPE|<!ENTITY|\0/i.test(xml)) throw new Error('Unsupported DTD or NUL in EPUB XML');
  const bad = [];
  const parser = new DOMParser({ errorHandler: {
    warning: message => bad.push(message),
    error: message => bad.push(message),
    fatalError: message => bad.push(message),
  } });
  const doc = parser.parseFromString(xml, 'application/xml');
  if (bad.length || !doc?.documentElement || doc.getElementsByTagName('parsererror').length) {
    throw new Error('Malformed EPUB XML (' + name + ')');
  }
  return doc.documentElement;
}

function extractParagraphs(body) {
  const paragraphs = [], pending = [];
  function flush() {
    const text = textFor(pending.join(''));
    if (text) paragraphs.push(text);
    pending.length = 0;
  }
  function walk(node, depth) {
    if (depth > 256) throw new Error('EPUB nesting is too deep');
    if (node.nodeType === 3 || node.nodeType === 4) {
      pending.push(node.nodeValue);
      return;
    }
    if (node.nodeType !== 1) return;
    const name = node.localName.toLowerCase();
    if (SKIP.test(name) || node.hasAttribute('hidden') ||
        /^true$/i.test(node.getAttribute('aria-hidden')) ||
        /(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\s*(?:!important\s*)?(?:;|$)/i
          .test(node.getAttribute('style'))) return;
    if (BLOCK.test(name)) flush();
    for (let el = node.firstChild; el; el = el.nextSibling) walk(el, depth + 1);
    if (BLOCK.test(name)) flush();
  }
  walk(body, 0);
  flush();
  return paragraphs;
}

function tocNavigation(doc) {
  const navs = doc.getElementsByTagNameNS('*', 'nav');
  let fallback = null;
  for (let i = 0; i < navs.length; i++) {
    const nav = navs[i];
    const type = nav.getAttributeNS('http://www.idpf.org/2007/ops', 'type') ||
      nav.getAttribute('epub:type') || nav.getAttribute('role');
    if (/(^|\s)(toc|doc-toc)(\s|$)/.test(type)) return nav;
    if (!type && !fallback) fallback = nav;
  }
  return fallback;
}

async function chapterTitles(opfPath, manifestItems, spine, readXml) {
  const items = [...manifestItems.values()];
  const nav = items.find(item => /(^|\s)nav(\s|$)/.test(item.getAttribute('properties')));
  const ncx = manifestItems.get(spine.getAttribute('toc')) ||
    items.find(item => item.getAttribute('media-type') === 'application/x-dtbncx+xml');
  const titles = new Map();
  // Match physical spine files, not basenames, fragments or TOC order. EPUB3
  // takes precedence; a legacy NCX can still fill in missing labels.
  for (const [item, legacy] of [[nav, false], [ncx, true]]) {
    if (!item) continue;
    let path, doc;
    try {
      path = archivePath(opfPath, item.getAttribute('href'));
      doc = await readXml(path);
    } catch (error) {
      if (error instanceof RangeError) throw error; // Never suppress extraction limits.
      continue; // Missing/broken navigation is optional; spine files are not.
    }
    const root = legacy ? child(doc, 'navMap') : tocNavigation(doc);
    if (!root) continue;
    const links = root.getElementsByTagNameNS('*', legacy ? 'navPoint' : 'a');
    for (let i = 0; i < links.length; i++) {
      const link = links[i];
      const ref = legacy ? child(link, 'content')?.getAttribute('src') : link.getAttribute('href');
      const label = legacy ? child(link, 'navLabel') : link;
      const title = textFor(label?.textContent || '');
      if (!ref || !title) continue;
      let target;
      try { target = archivePath(path, ref); }
      catch { continue; } // Bad, external or escaping link: keep valid neighbors.
      if (!titles.has(target)) titles.set(target, title);
    }
  }
  return titles;
}

function firstHeading(body) {
  const elements = body.getElementsByTagName('*');
  for (let i = 0; i < elements.length; i++) {
    if (/^h[1-3]$/i.test(elements[i].localName)) {
      const title = textFor(elements[i].textContent);
      if (title) return title;
    }
  }
  return '';
}

async function bookFromEpub(bytes) {
  const zip = await JSZip.loadAsync(bytes);
  let extracted = 0;
  async function readXml(path) {
    const file = zip.file(path);
    if (!file || (file.unsafeOriginalName && file.unsafeOriginalName !== path)) {
      throw new Error('Missing or unsafe EPUB archive entry: ' + path);
    }
    const buffers = [];
    let size = 0;
    for await (const chunk of Readable.wrap(file.nodeStream('nodebuffer'))) {
      extracted += chunk.length;
      size += chunk.length;
      if (size > MAX_XML || extracted > MAX_ARCHIVE) throw new RangeError('EPUB text exceeds the extraction limit');
      buffers.push(chunk);
    }
    const bytes = Buffer.concat(buffers, size);
    const encoding = bytes[0] === 0xff && bytes[1] === 0xfe ? 'utf-16le'
      : bytes[0] === 0xfe && bytes[1] === 0xff ? 'utf-16be' : 'utf-8';
    return parseXml(new TextDecoder(encoding, { fatal: true }).decode(bytes), path);
  }
  const container = await readXml('META-INF/container.xml');
  const rootfile = child(child(container, 'rootfiles') || container, 'rootfile');
  if (!rootfile) throw new Error('Missing EPUB rootfile');
  const opfPath = archivePath('', rootfile.getAttribute('full-path'));
  const pkg = await readXml(opfPath);
  const manifest = child(pkg, 'manifest'), spine = child(pkg, 'spine'), meta = child(pkg, 'metadata');
  if (pkg.localName !== 'package' || !manifest || !spine) throw new Error('Missing EPUB package manifest or spine');
  const manifestItems = new Map();
  for (let item = manifest.firstChild; item; item = item.nextSibling) {
    if (item.nodeType !== 1 || item.localName !== 'item') continue;
    const id = item.getAttribute('id');
    if (!id || manifestItems.has(id)) throw new Error('Invalid or repeated EPUB manifest ID');
    manifestItems.set(id, item);
  }
  const titles = await chapterTitles(opfPath, manifestItems, spine, readXml);
  const chapters = [];
  for (let ref = spine.firstChild; ref; ref = ref.nextSibling) {
    if (ref.nodeType !== 1 || ref.localName !== 'itemref') continue;
    const item = manifestItems.get(ref.getAttribute('idref'));
    if (!item || !/(?:application\/xhtml\+xml|text\/html)$/i.test(item.getAttribute('media-type'))) {
      throw new Error('EPUB spine must reference text XHTML chapters');
    }
    const path = archivePath(opfPath, item.getAttribute('href'));
    const html = await readXml(path);
    const body = child(html, 'body'), head = child(html, 'head');
    if (html.localName !== 'html' || !body) throw new Error('EPUB chapter has no XHTML body');
    const paragraphs = extractParagraphs(body);
    const title = titles.get(path) || firstHeading(body) || (head && textFor(child(head, 'title')?.textContent || '')) ||
      'Chapter ' + (chapters.length + 1);
    chapters.push({ title, paragraphs });
  }
  if (!chapters.length || !chapters.some(chapter => chapter.paragraphs.length)) throw new Error('EPUB has no readable text');
  const titleNode = meta && child(meta, 'title'), authorNode = meta && child(meta, 'creator');
  const title = titleNode && textFor(titleNode.textContent) || 'WordDrizzle';
  const author = authorNode && textFor(authorNode.textContent) || '';
  // Chapter separators and paragraph boundaries are encoded unambiguously;
  // neither transport bytes nor metadata and dictionaries change book identity.
  const bookId = createHash('sha256').update('worddrizzle.epub-text.v1\n')
    .update(JSON.stringify(chapters.map(chapter => chapter.paragraphs))).digest('hex');
  return { bookId, title, author, chapters };
}

function writeContent(path, book, dictionary) {
  const db = new DatabaseSync(path);
  try {
    return transaction(db, () => {
      db.exec('PRAGMA application_id = ' + CONTENT_ID + '; PRAGMA user_version = ' + VERSION);
      db.exec(contentDdl);
      const meta = db.prepare('INSERT INTO meta (key, value) VALUES (?, ?)');
      for (const [key, value] of [['schema_version', String(VERSION)], ['book_id', book.bookId],
        ['title', book.title], ['author', book.author]]) meta.run(key, value);
      const chapterRow = db.prepare('INSERT INTO chapters VALUES (?, ?, ?)');
      const paragraphRow = db.prepare('INSERT INTO paragraphs VALUES (?, ?, ?, ?)');
      const wordRow = db.prepare('INSERT INTO dictionary VALUES (?, ?, ?, ?, ?)');
      let rowCount = 0;
      for (const [chapterIndex, { title, paragraphs }] of book.chapters.entries()) {
        chapterRow.run(chapterIndex, title, paragraphs.join('\n').length);
        let offset = 0;
        for (const [i, text] of paragraphs.entries()) {
          paragraphRow.run(chapterIndex, i, offset, text);
          offset += text.length + 1; // UTF-16 code units plus one implicit LF before the next paragraph.
          rowCount++;
        }
      }
      for (const row of dictionary) wordRow.run(...row);
      return rowCount;
    });
  } finally { db.close(); }
}

export async function prepareNativeDb({
  sample = false, epubPath, dictionaryPath, contentPath = 'content.sqlite', statePath = 'user_state.sqlite',
} = {}) {
  if (!!sample === !!epubPath) throw new Error('Choose exactly one of --sample and --epub');
  const content = destination(contentPath), state = destination(statePath);
  const input = epubPath ? inputFile(epubPath, '.epub', MAX_ARCHIVE) : null;
  const dict = dictionaryPath ? inputFile(dictionaryPath, '.json', MAX_XML) : null;
  rejectAliases([content, state, input, dict].filter(Boolean));
  verifyExistingState(state);
  verifyReplaceable(content);
  const dictionary = dictionaryRows(dict
    ? JSON.parse(readFileSync(dict.path, 'utf8').replace(/^\uFEFF/, ''))
    : sample ? sampleDictionary : []);
  const book = await bookFromEpub(input ? readFileSync(input.path) : await sampleBook());
  // Stage in the destination's filesystem; previous content is replaced only by a completed DB.
  const scratch = mkdtempSync(join(dirname(content.path), '.worddrizzle-db-'));
  try {
    const staged = join(scratch, 'content.sqlite');
    const paragraphs = writeContent(staged, book, dictionary);
    verifyReplaceable(destination(content.path));
    initUserState(state.path);
    renameSync(staged, content.path);
    return { bookId: book.bookId, title: book.title, chapters: book.chapters.length,
      paragraphs, dictionary: dictionary.length };
  } finally { rmSync(scratch, { recursive: true, force: true }); }
}

export async function runCli() {
  try {
    const { values } = parseArgs({ options: {
      help: { type: 'boolean' }, sample: { type: 'boolean' }, epub: { type: 'string' },
      dict: { type: 'string' }, content: { type: 'string' }, state: { type: 'string' },
      mdx: { type: 'string' }, idx: { type: 'string' }, dictionary: { type: 'string' }, frequency: { type: 'string' },
    } });
    if (values.help) {
      console.log('Usage: node tools/prepare-native-db.mjs (--sample | --epub <book.epub>) ' +
        '[--dict <mini.json>] [--content content.sqlite] [--state user_state.sqlite]\n' +
        '   or: node tools/prepare-native-db.mjs --idx <words.idx> --dict <words.dict> ' +
        '--dictionary dictionary.sqlite [--frequency <coca.json>]\n' +
        '   or: node tools/prepare-native-db.mjs --mdx <name.mdx> ' +
        '[--dictionary dictionaries/<name>.sqlite] [--frequency <coca.json>]\n' +
        '       Unencrypted MDX 1.2/2.0, stored or zlib blocks only.');
    } else if ('mdx' in values) {
      if (['sample', 'epub', 'content', 'state', 'idx', 'dict'].some(key => key in values)) {
        throw new Error('MDX cannot be combined with book or StarDict conversion options');
      }
      console.log(JSON.stringify(prepareMdx({ mdxPath: values.mdx, dictionaryPath: values.dictionary,
        frequencyPath: values.frequency })));
    } else if ('idx' in values || 'dictionary' in values || 'frequency' in values) {
      if (['sample', 'epub', 'content', 'state'].some(key => key in values)) {
        throw new Error('StarDict and book conversion options cannot be combined');
      }
      console.log(JSON.stringify(prepareStarDict({ idxPath: values.idx, dictPath: values.dict,
        dictionaryPath: values.dictionary, frequencyPath: values.frequency })));
    } else {
      console.log(JSON.stringify(await prepareNativeDb({ sample: values.sample, epubPath: values.epub,
        dictionaryPath: values.dict, contentPath: values.content, statePath: values.state })));
    }
  } catch (error) {
    console.error('Could not prepare WordDrizzle databases: ' + error.message);
    process.exitCode = 1;
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) await runCli();
