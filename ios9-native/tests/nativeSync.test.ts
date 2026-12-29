import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { test, type TestContext } from 'node:test';
import { fileURLToPath } from 'node:url';
import { deflateSync } from 'node:zlib';
import JSZip from 'jszip';
import { existsSync } from 'node:fs';
// Test the current Web implementation, never the archived branch's application.
const webRoot = new URL('../../web/services/wordbook.ts', import.meta.url);
const { formatWordbookYaml, parseWordbookFile } = await import(
  existsSync(webRoot) ? webRoot.href : new URL('../../services/wordbook.ts', import.meta.url).href
);
import {
  mergeNativeSync, normalizeWordKey, parseNativeSync, restoreNativeSync,
  serializeNativeSync, validateNativeSync, type NativeSyncDocument
} from './reference/v2.ts';

const cli = fileURLToPath(new URL('../../tools/prepare-native-db.mjs', import.meta.url));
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

async function writeEpub(path: string, changed = false, wrapped = false, toc?: 'ncx' | 'nav' | 'unsafe-spine') {
  const zip = new JSZip();
  const date = new Date('2020-01-01T00:00:00Z');
  const file = (name: string, text: string) => zip.file(name, text, { date });
  file('mimetype', 'application/epub+zip');
  file('META-INF/container.xml', `<?xml version="1.0"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="book/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>`);
  const ncx = toc === 'ncx';
  const openingHref = toc === 'unsafe-spine' ? '%2E%2E/%2E%2E/book/opening.xhtml' : 'opening.xhtml';
  file('book/content.opf', `<package xmlns="http://www.idpf.org/2007/opf" version="${ncx ? '2.0' : '3.0'}" unique-identifier="id">
    <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:identifier id="id">test-native</dc:identifier><dc:title>Synthetic Walk</dc:title><dc:creator>Test Author</dc:creator>
    </metadata>
    <manifest>
      <item id="late" href="late.xhtml" media-type="application/xhtml+xml"/>
      <item id="first" href="${openingHref}" media-type="application/xhtml+xml"/>
      ${ncx ? '<item id="n" href="toc/toc.ncx" media-type="application/x-dtbncx+xml"/>' : ''}
      ${toc === 'nav' ? '<item id="n" href="toc/nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>' : ''}
    </manifest>
    <spine${ncx ? ' toc="n"' : ''}><itemref idref="first"/><itemref idref="late"/></spine>
  </package>`);
  // Navigation order differs from spine order; targets are relative to the TOC, not the OPF.
  if (ncx) file('book/toc/toc.ncx', `<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
    <navPoint id="two"><navLabel><text>Nightfall</text></navLabel><content src="../late.xhtml#end"/>
      <navPoint id="one"><navLabel><text>Tea &amp; Dawn</text></navLabel><content src="../%6Fpening.xhtml#start"/></navPoint>
    </navPoint></navMap></ncx>`);
  if (toc === 'nav') file('book/toc/nav.xhtml', `<html xmlns="http://www.w3.org/1999/xhtml"
    xmlns:epub="http://www.idpf.org/2007/ops"><body>
    <nav epub:type="landmarks"><a href="../opening.xhtml">Wrong nav</a></nav>
    <nav epub:type="toc"><ol>
      <li><a href="../../../book/opening.xhtml">Escaped</a></li>
      <li><a href="https://example.invalid/book/opening.xhtml">External</a></li>
      <li><a href="../late.xhtml#end">Nightfall</a><ol>
        <li><a href="../%6Fpening.xhtml#start">Tea &amp; <em>Dawn</em></a></li>
      </ol></li>
    </ol></nav></body></html>`);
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

// Generate tiny unencrypted MDX streams independently of the decoder. The
// final four bytes of an RFC 1950 stream are the big-endian Adler-32 checksum.
function syntheticMdx(version: '1.2' | '2.0', encoding: 'utf8' | 'utf16le', options: {
  encrypted?: string; codec?: number; badOffset?: boolean; overSize?: boolean; badCount?: boolean;
} = {}) {
  const v2 = version === '2.0', unit = encoding === 'utf8' ? 1 : 2;
  const number = (n: number, width = v2 ? 8 : 4) => {
    const bytes = Buffer.alloc(width);
    if (width === 8) bytes.writeBigUInt64BE(BigInt(n));
    else bytes.writeUIntBE(n, 0, width);
    return bytes;
  };
  const checksum = (b: Buffer) => deflateSync(b).subarray(-4);
  const block = (bytes: Buffer, codec: number) => Buffer.concat([
    number(codec, 4).reverse(), checksum(bytes), codec === 0 ? bytes : deflateSync(bytes)
  ]);
  const header = Buffer.from('<Dictionary GeneratedByEngineVersion="' + version + '" Encrypted="' +
    (options.encrypted ?? 'No') + '" Encoding="' + (unit === 1 ? 'UTF-8' : 'UTF-16') + '"/>\r\n\0', 'utf16le');
  const entries = [
    ['CAFE\u0301', '<style>.hidden{}</style><div>n. 咖啡馆；咖啡厅</div>'],
    ['café', '咖啡'], ['Café', '咖啡'], ['Dogs', '<script>no()</script><p>n. &#x72D7;；犬</p>'],
    ['river', 'n. 河，江；河流\n(中高 664/876)']
  ];
  const definitions = entries.map(([, detail]) => Buffer.from(detail + '\0', encoding));
  let offset = 0;
  const pairs = entries.map(([word], i) => {
    const key = Buffer.from(word, encoding);
    const item = Buffer.concat([number(options.badOffset && i === 2 ? 0 : offset), key, Buffer.alloc(unit)]);
    offset += definitions[i].length;
    return { item, boundary: Buffer.concat([number(key.length / unit, v2 ? 2 : 1), key, Buffer.alloc(v2 ? unit : 0)]) };
  });
  const keyInfo: Buffer[] = [];
  const keyBlocks = [pairs.slice(0, 2), pairs.slice(2)].map((part, i) => {
    const bytes = Buffer.concat(part.map(x => x.item));
    const data = block(bytes, options.codec ?? (i ? 0 : 2));
    keyInfo.push(number(part.length), part[0].boundary, part[part.length - 1].boundary,
      number(data.length), number(bytes.length));
    return data;
  });
  const index = Buffer.concat(keyInfo);
  const info = v2 ? block(index, 2) : index;
  const preamble = Buffer.concat([number(keyBlocks.length), number(entries.length),
    ...(v2 ? [number(index.length)] : []), number(info.length), number(Buffer.concat(keyBlocks).length)]);
  const all = Buffer.concat(definitions);
  const split = all.indexOf(Buffer.from('咖', encoding)) + 1; // split mid-character
  const sizes: Buffer[] = [];
  const records = [all.subarray(0, split), all.subarray(split)].map((bytes, i) => {
    const data = block(bytes, i ? 2 : 0);
    sizes.push(number(data.length), number(options.overSize ? 2 ** 31 : bytes.length));
    return data;
  });
  return Buffer.concat([
    number(header.length, 4), header, checksum(header).reverse(), preamble, ...(v2 ? [checksum(preamble)] : []),
    info, ...keyBlocks, number(records.length), number(options.badCount ? 1 : entries.length),
    number(Buffer.concat(sizes).length), number(Buffer.concat(records).length), ...sizes, ...records
  ]);
}

function mdxCli(path: ReturnType<typeof sandbox>, bytes: Buffer, ...flags: string[]) {
  writeFileSync(path('Pocket.mdx'), bytes);
  return JSON.parse(execFileSync(process.execPath, [cli, '--mdx', 'Pocket.mdx', ...flags], {
    cwd: path('.'), encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']
  }));
}

test('MDX 1.2 and 2.0 decode mixed blocks, byte offsets and UTF-16 keys into indexed WDDI v1', t => {
  const path = sandbox(t);
  writeFileSync(path('rank.json'), JSON.stringify([{ headword: 'DOGS', lemma: 'Dog', freq_rank: 819 }]));
  for (const version of ['1.2', '2.0'] as const) {
    for (const encoding of ['utf8', 'utf16le'] as const) {
      const flags = version === '2.0' ? ['--frequency', 'rank.json', '--dictionary', 'custom.sqlite'] : [];
      assert.equal(mdxCli(path, syntheticMdx(version, encoding), ...flags).entries, 3);
      withDb(path(flags.length ? 'custom.sqlite' : 'dictionaries/Pocket.sqlite'), db => {
        assert.equal(db.prepare('PRAGMA application_id').get()?.application_id, 0x57444449);
        assert.equal(db.prepare('PRAGMA user_version').get()?.user_version, 1);
        assert.equal(db.prepare('PRAGMA integrity_check').get()?.integrity_check, 'ok');
        const lookup = db.prepare('SELECT * FROM dictionary WHERE headword = ?');
        assert.deepEqual({ ...lookup.get('café') }, {
          headword: 'café', lemma: 'café', freq_rank: null, brief_zh: '咖啡馆',
          detail_text: '<style>.hidden{}</style><div>n. 咖啡馆；咖啡厅</div>\n咖啡'
        });
        assert.deepEqual({ ...lookup.get('dogs') }, {
          headword: 'dogs', lemma: flags.length ? 'dog' : 'dogs', freq_rank: flags.length ? 819 : null,
          brief_zh: '狗', detail_text: '<script>no()</script><p>n. &#x72D7;；犬</p>'
        });
        assert.equal(lookup.get('river')?.freq_rank, 876);
        assert.equal(db.prepare('PRAGMA index_list(dictionary)').all().length, 3);
      }, true);
    }
  }
});

test('MDX integrity, bounds, encryption and role checks preserve previous outputs after failures', t => {
  const path = sandbox(t);
  const good = syntheticMdx('2.0', 'utf8');
  mdxCli(path, good);
  run(path, ['--sample']);
  const files = ['dictionaries/Pocket.sqlite', 'content.sqlite', 'user_state.sqlite'];
  const before = files.map(name => readFileSync(path(name)));
  for (const target of files.slice(1)) assert.throws(() => mdxCli(path, good, '--dictionary', target));
  assert.throws(() => mdxCli(path, good, '--idx', 'x.idx'));
  assert.throws(() => mdxCli(path, good.subarray(0, -1)), /record section/);
  const corrupt = Buffer.from(good);
  corrupt[8] ^= 1;
  assert.throws(() => mdxCli(path, corrupt), /header checksum/);
  const damaged = Buffer.from(good);
  damaged[damaged.length - 1] ^= 1;
  assert.throws(() => mdxCli(path, damaged));
  for (const [input, reason] of [
    [{ encrypted: '2' }, /encryption/], [{ codec: 1 }, /compression/], [{ badOffset: true }, /offset order/],
    [{ overSize: true }, /block sizes/], [{ badCount: true }, /record counts/]
  ] as const) assert.throws(() => mdxCli(path, syntheticMdx('1.2', 'utf16le', input)), reason);
  assert.deepEqual(files.map(name => readFileSync(path(name))), before);
});

function starDict(path: ReturnType<typeof sandbox>, entries: [string, string][]) {
  const records: Buffer[] = [], definitions: Buffer[] = [];
  let offset = 0;
  for (const [word, text] of entries) {
    const bytes = Buffer.from(text);
    const range = Buffer.alloc(8);
    range.writeUInt32BE(offset, 0);
    range.writeUInt32BE(bytes.length, 4);
    records.push(Buffer.from(word + '\0'), range);
    definitions.push(bytes);
    offset += bytes.length;
  }
  writeFileSync(path('test.idx'), Buffer.concat(records));
  writeFileSync(path('test.dict'), Buffer.concat(definitions));
  return (output = 'dictionary.sqlite', ...extra: string[]) => JSON.parse(execFileSync(process.execPath, [
    cli, '--idx', path('test.idx'), '--dict', path('test.dict'), '--dictionary', path(output), ...extra
  ], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }));
}

test('StarDict CLI imports byte ranges, merges normalized senses and optionally joins COCA ranks', t => {
  const path = sandbox(t);
  const longLine = '灯'.repeat(63) + '😀尾';
  const convert = starDict(path, [
    ['CAFE\u0301', '咖啡馆\nA café.'], ['café', '咖啡'], ['tea', longLine], ['toast', '烤面包']
  ]);
  assert.equal(convert().entries, 3);
  withDb(path('dictionary.sqlite'), db => {
    assert.equal(db.prepare('SELECT count(freq_rank) n FROM dictionary').get()?.n, 0);
  }, true);
  writeFileSync(path('coca.json'), JSON.stringify({ café: 234, toast: 123 }));
  assert.equal(convert('dictionary.sqlite', '--frequency', path('coca.json')).entries, 3);
  withDb(path('dictionary.sqlite'), db => {
    assert.equal(db.prepare('PRAGMA application_id').get()?.application_id, 0x57444449);
    assert.equal(db.prepare('PRAGMA user_version').get()?.user_version, 1);
    assert.equal(db.prepare('PRAGMA integrity_check').get()?.integrity_check, 'ok');
    const lookup = db.prepare('SELECT * FROM dictionary WHERE headword = ?');
    assert.deepEqual({ ...lookup.get('café') }, {
      headword: 'café', lemma: 'café', freq_rank: 234, brief_zh: '咖啡馆', detail_text: '咖啡馆\nA café.\n咖啡'
    });
    assert.equal(lookup.get('tea')?.brief_zh, '灯'.repeat(63) + '😀');
    assert.equal(lookup.get('tea')?.detail_text, longLine);
    assert.equal(lookup.get('tea')?.freq_rank, null);
    assert.equal(lookup.get('toast')?.freq_rank, 123);
    assert.equal(db.prepare("SELECT name FROM sqlite_master WHERE name IN ('vocab','reading_progress','chapters')").get(), undefined);
    for (const key of ['headword', 'lemma', 'freq_rank']) {
      const plan = db.prepare('EXPLAIN QUERY PLAN SELECT * FROM dictionary WHERE ' + key + ' = ?').all('tea');
      assert.ok(plan.some(row => /SEARCH\b.*INDEX/i.test(String(row.detail))), JSON.stringify(plan));
    }
    assert.throws(() => db.exec('DELETE FROM dictionary'), /read.?only/i);
  }, true);
});

test('StarDict concise-bing keeps full definitions but shows short senses and prefers external > COCA > BNC', t => {
  const path = sandbox(t);
  const dog = '*[dɒg]   -K4\nn. 狗；丑女人；卑鄙的人；(俚)朋友\nvt. 跟踪；尾随\n\n[时态] dogged, dogging, dogs\n(中高 753/819)';
  const convert = starDict(path, [
    ['dog', dog],
    ['river', '/ˈrɪvə/\r\n[复数] rivers\r\nn. 河，江; 河流\r\n(中高 664/876)'],
    ['walk', '*[wɔːk]   -K4\n[时态] walked\nn.&v. 步行，走；散步\n(中高 458/0)']
  ]);
  const lookup = 'SELECT brief_zh, freq_rank FROM dictionary WHERE headword = ?';
  convert();
  withDb(path('dictionary.sqlite'), db => {
    const query = db.prepare(lookup);
    assert.deepEqual({ ...query.get('dog') }, { brief_zh: '狗', freq_rank: 819 });
    assert.deepEqual({ ...query.get('river') }, { brief_zh: '河，江', freq_rank: 876 });
    assert.deepEqual({ ...query.get('walk') }, { brief_zh: '步行，走', freq_rank: 458 });
    assert.equal(db.prepare('SELECT detail_text FROM dictionary WHERE headword = ?').get('dog')?.detail_text, dog);
  }, true);

  writeFileSync(path('override.json'), JSON.stringify({ dog: 42 }));
  convert('dictionary.sqlite', '--frequency', path('override.json'));
  withDb(path('dictionary.sqlite'), db => {
    const query = db.prepare(lookup);
    assert.equal(query.get('dog')?.freq_rank, 42);
    assert.equal(query.get('river')?.freq_rank, 876);
    assert.equal(query.get('walk')?.freq_rank, 458);
  }, true);
});

test('StarDict skips annotations, abbreviates long senses safely and falls back for English or phonetics only', t => {
  const path = sandbox(t);
  const capped = '灯'.repeat(15) + '𠮷';
  starDict(path, [
    ['beacon', 'signal\n(中高 0/0)\nn. 灯塔，指引船只安全航行的建筑物。'],
    ['lamp', '*[læmp]\nn. ' + capped + '尾'],
    ['pet', '/pet/\nn. a tame animal; a favourite'],
    ['sound', '*[saʊnd]']
  ])();
  withDb(path('dictionary.sqlite'), db => {
    const query = db.prepare('SELECT brief_zh, freq_rank FROM dictionary WHERE headword = ?');
    assert.deepEqual({ ...query.get('beacon') }, { brief_zh: '灯塔', freq_rank: null });
    assert.equal(query.get('lamp')?.brief_zh, capped);
    assert.equal(query.get('pet')?.brief_zh, 'a tame animal');
    assert.equal(query.get('sound')?.brief_zh, '*[saʊnd]');
  }, true);
});

test('bad StarDict ranges, truncated records and invalid ranks cannot replace a good DB or cross database roles', t => {
  const path = sandbox(t);
  run(path, ['--sample']);
  const convert = starDict(path, [['one', '一'], ['two', '二']]);
  convert();
  const files = ['dictionary.sqlite', 'content.sqlite', 'user_state.sqlite'];
  const before = files.map(name => readFileSync(path(name)));
  assert.throws(() => convert('content.sqlite'));
  assert.throws(() => convert('user_state.sqlite'));
  assert.throws(() => run(path, ['--sample'], 'dictionary.sqlite'));
  writeFileSync(path('bad.json'), '{"one":-1}');
  assert.throws(() => convert('dictionary.sqlite', '--frequency', path('bad.json')));
  const idx = readFileSync(path('test.idx'));
  writeFileSync(path('test.idx'), idx.subarray(0, -1));
  assert.throws(() => convert());
  idx.writeUInt32BE(0xffffffff, idx.length - 8);
  writeFileSync(path('test.idx'), idx);
  assert.throws(() => convert());
  assert.deepEqual(files.map(name => readFileSync(path(name))), before);
});

test('EPUB2 NCX and EPUB3 nav resolve true labels by path, not TOC order, without shifting book identity', async t => {
  const path = sandbox(t);
  const convert = () => run(path, ['--epub', path('demo.epub')]);
  await writeEpub(path('demo.epub'));
  const { bookId } = JSON.parse(convert());
  assert.match(bookId, /^[a-f0-9]{64}$/);
  for (const toc of ['ncx', 'nav'] as const) {
    await writeEpub(path('demo.epub'), false, false, toc);
    assert.equal(JSON.parse(convert()).bookId, bookId);
    withDb(path('content.sqlite'), db => {
      assert.deepEqual(db.prepare('SELECT title FROM chapters ORDER BY chapter_index').all().map(row => row.title),
        ['Tea & Dawn', 'Nightfall'], toc);
    }, true);
  }
  const before = readFileSync(path('content.sqlite'));
  await writeEpub(path('demo.epub'), false, false, 'unsafe-spine');
  assert.throws(convert);
  assert.deepEqual(readFileSync(path('content.sqlite')), before);
});

test('two books keep independent anchors and one shared vocabulary through reimport', async t => {
  const path = sandbox(t);
  mkdirSync(path('books'));
  await writeEpub(path('one.epub'));
  await writeEpub(path('two.epub'), true);
  const convert = (name: string) => JSON.parse(run(path, ['--epub', path(name + '.epub')], 'books/' + name + '.sqlite')).bookId;
  const first = convert('one');
  const state = path('user_state.sqlite');
  withDb(state, db => {
    db.prepare('INSERT INTO vocab VALUES (?,?,?,?,?,?,?)').run('tea', 'w', second, first, 0, paragraph.length + 1, early);
    db.prepare('INSERT INTO reading_progress VALUES (?,?,?,?,?)').run(first, 0, 1, paragraph.length + 1, early);
  });
  const previous = readFileSync(state);
  const other = convert('two');
  assert.notEqual(other, first);
  assert.deepEqual(readFileSync(state), previous);
  withDb(state, db => {
    db.prepare('INSERT INTO reading_progress VALUES (?,?,?,?,?)').run(other, 1, 0, 2, later);
    db.prepare('UPDATE vocab SET rating=?, updated_at=? WHERE word_key=?').run('5', later, 'tea');
  });
  assert.equal(convert('one'), first);
  withDb(state, db => {
    assert.deepEqual(db.prepare('SELECT book_id, char_offset FROM reading_progress ORDER BY updated_at')
      .all().map(row => [row.book_id, row.char_offset]), [[first, paragraph.length + 1], [other, 2]]);
    assert.deepEqual(db.prepare('SELECT word_key, rating, context_sentence, book_id FROM vocab')
      .all().map(row => [row.word_key, row.rating, row.context_sentence, row.book_id]), [['tea', '5', second, first]]);
  }, true);
});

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
test('N4 golden native → web → native exchange keeps all context, UTF-16 anchors and progress winners', t => {
  const path = sandbox(t);
  run(path, ['--sample']);
  const sentence = 'A 😀 café opens at dawn.';
  const offset = sentence.indexOf('café');
  assert.equal(offset, 5); // Not the UTF-8 byte position or code-point position.
  const wire = `{
    "reading_progress":[{"updated_at":${early},"char_offset":${offset},"para_index":0,"chapter_index":0,"book_id":"${bookA}"}],
    "vocab":[
      {"updated_at":${early},"char_offset":${offset},"chapter_index":0,"book_id":"${bookA}","context_sentence":"A \\ud83d\\ude00 caf\\u00e9 opens at dawn.","rating":"2","word_key":"caf\\u00e9"},
      {"updated_at":${later},"char_offset":null,"chapter_index":null,"book_id":null,"context_sentence":"Path C:\\/sample","rating":"i","word_key":"skip"}
    ],
    "source_platform":"ios9-native","exported_at":"2025-10-09T08:53:21Z","format_version":2
  }`;
  const local = parseNativeSync(wire);
  assert.equal(local.vocab[0].context_sentence, sentence);
  assert.equal(local.vocab[0].char_offset, offset);
  assert.equal(local.vocab[1].context_sentence, 'Path C:/sample');
  const imported = validateNativeSync({
    ...envelope([
      { ...local.vocab[0], rating: '5', updated_at: later },
      { ...local.vocab[1], rating: 'w' },
      word('review', '1', later)
    ], [anchor(bookA, 1, 2, 19, later), anchor(bookB, 0, 0, 0, later)]),
    source_platform: 'ios9-html'
  });
  const { merged, backup, conflicts } = mergeNativeSync(local, serializeNativeSync(imported));
  assert.deepEqual(conflicts.map(c => [c.table, c.key, c.winner]), [
    ['vocab', 'café', 'incoming'], ['vocab', 'skip', 'local'], ['reading_progress', bookA, 'incoming']
  ]);
  assert.deepEqual(restoreNativeSync(backup), local);
  assert.deepEqual(parseNativeSync(serializeNativeSync(merged)), merged);

  const state = path('user_state.sqlite');
  withDb(state, db => {
    const vocab = db.prepare('INSERT INTO vocab VALUES (?,?,?,?,?,?,?)');
    for (const row of merged.vocab) {
      vocab.run(row.word_key, row.rating, row.context_sentence, row.book_id, row.chapter_index, row.char_offset, row.updated_at);
    }
    const progress = db.prepare('INSERT INTO reading_progress VALUES (?,?,?,?,?)');
    for (const row of merged.reading_progress) {
      progress.run(row.book_id, row.chapter_index, row.para_index, row.char_offset, row.updated_at);
    }
    const reread = validateNativeSync({
      format_version: 2, source_platform: 'ios9-native', exported_at: local.exported_at,
      vocab: db.prepare('SELECT * FROM vocab').all(),
      reading_progress: db.prepare('SELECT * FROM reading_progress').all()
    });
    assert.deepEqual(reread, merged);
    assert.equal(reread.vocab[0].rating, '5');
    assert.equal(reread.vocab[1].book_id, null);
    assert.equal(reread.vocab[2].rating, 'i');
    assert.equal(reread.reading_progress.find(x => x.book_id === bookA)?.char_offset, 19);
  });
});

test('U5 v2 keeps overlapping words and phrases distinct across SQLite → Web → native', t => {
  const path = sandbox(t);
  run(path, ['--sample']);
  const sentence = '😀 Try a cup of Cafe\u0301 Noir.';
  const key = normalizeWordKey('  A CUP OF CAFE\u0301 Noir  ');
  assert.equal(key, 'a cup of café noir');
  const offset = sentence.indexOf('a cup');
  assert.equal(offset, 7); // TextKit and JS count the emoji as two UTF-16 units.
  const phrase = {
    ...word(key, '2'), context_sentence: sentence, book_id: bookA, chapter_index: 3, char_offset: offset
  };
  const native = withDb(path('user_state.sqlite'), db => {
    const insert = db.prepare('INSERT INTO vocab VALUES (?,?,?,?,?,?,?)');
    insert.run(key, '2', sentence, bookA, 3, offset, early);
    insert.run('café', 'w', null, null, null, null, early);
    db.prepare('INSERT INTO reading_progress VALUES (?,?,?,?,?)').run(bookA, 3, 0, offset, early);
    return validateNativeSync({
      format_version: 2, source_platform: 'ios9-native', exported_at: stamp,
      vocab: db.prepare('SELECT * FROM vocab').all(),
      reading_progress: db.prepare('SELECT * FROM reading_progress').all()
    });
  });
  // The reader's 2–5 word selection limit must not truncate older entries.
  const legacy = word('a cup of café noir at dawn', 'i');
  const web = envelope([word('café noir', '1'), legacy]);
  const received = mergeNativeSync(web, serializeNativeSync(native)).merged;
  assert.equal(received.source_platform, 'web');
  const selected = received.vocab.find(row => row.word_key === key);
  assert.ok(selected);
  assert.deepEqual(selected, phrase);
  selected.rating = '5';
  selected.updated_at = later;
  const { merged, backup, conflicts } = mergeNativeSync(native, serializeNativeSync(received));
  assert.deepEqual(conflicts.map(c => [c.key, c.winner]), [[key, 'incoming']]);
  assert.deepEqual(restoreNativeSync(backup), native);
  assert.deepEqual(parseNativeSync(serializeNativeSync(merged)), {
    ...native,
    vocab: [{ ...phrase, rating: '5', updated_at: later }, legacy, word('café', 'w'), word('café noir', '1')],
    reading_progress: [anchor(bookA, 3, 0, offset)]
  });
  for (const invalid of [' café noir', 'Café Noir', 'cafe\u0301 noir', 'café \u0000noir', 'café \ud800']) {
    const badWire = JSON.stringify({ ...received, vocab: [word(invalid, '4')] });
    assert.throws(() => mergeNativeSync(native, badWire), /word_key/);
  }
});

// Golden Web wire → v1 contract. The Node suite runs the Web codec and SQLite,
// not the iOS Objective-C parser. YAML has no timestamp or location metadata.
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

test('U7 timestamp-free YAML only fills gaps and preserves UTF-16 context, progress and the backup', t => {
  const path = sandbox(t);
  run(path, ['--sample']);
  const sentence = '😀\nNew York, "tea" and toast.';
  const offset = sentence.indexOf('New York');
  assert.equal(offset, 3);
  const phrase = { ...word('new york', '4', 0), context_sentence: sentence, book_id: bookA,
    chapter_index: 2, char_offset: offset };
  const local = validateNativeSync({
    ...envelope([phrase, word('tea', 'i', later), word('keep', 'w')], [anchor(bookA, 2, 1, offset)]),
    source_platform: 'ios9-native'
  });
  const incoming = yamlEnvelope(formatWordbookYaml({ 'New York': 'w', tea: '5', 'take off': 'i', river: '2' }));
  const { backup, merged, conflicts } = mergeNativeSync(local, incoming);
  assert.deepEqual(conflicts.map(c => [c.key, c.reason, c.winner]), [
    ['new york', 'same-timestamp', 'local'], ['tea', 'newer-local', 'local']
  ]);
  assert.deepEqual(merged.reading_progress, local.reading_progress);
  assert.deepEqual(merged.vocab, [word('keep', 'w'), phrase, word('river', '2', 0),
    word('take off', 'i', 0), word('tea', 'i', later)]);
  assert.deepEqual(mergeNativeSync(merged, incoming).merged, merged);

  const snapshot = path('backup-v2.json');
  writeFileSync(snapshot, serializeNativeSync(backup), { flag: 'wx', mode: 0o400 });
  assert.deepEqual(parseNativeSync(readFileSync(snapshot, 'utf8')), local);
  withDb(path('user_state.sqlite'), db => {
    const insert = db.prepare('INSERT INTO vocab VALUES (?,?,?,?,?,?,?)');
    db.exec('BEGIN IMMEDIATE');
    for (const row of merged.vocab) {
      insert.run(row.word_key, row.rating, row.context_sentence, row.book_id, row.chapter_index, row.char_offset, row.updated_at);
    }
    db.exec('COMMIT');
    const rows = db.prepare('SELECT * FROM vocab').all();
    assert.deepEqual(validateNativeSync({ ...merged, vocab: rows }), merged);
  });
  // A later timestamped v2 document can still upgrade a YAML-only entry.
  const upgrade = mergeNativeSync(merged, envelope([word('river', '5', later)]));
  assert.equal(upgrade.merged.vocab.find(row => row.word_key === 'river')?.rating, '5');
  assert.deepEqual(restoreNativeSync(backup), local);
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

// Run the actual additive SQL, not a parallel CREATE TABLE fixture. The
// surrounding Objective-C open/backup/rollback calls still require iOS.
test('V1 WDStorage migration SQL keeps populated v1 state and accepts all JSON v2 tables', () => {
  const source = readFileSync(new URL('../Sources/WDStorage.m', import.meta.url), 'utf8');
  function sql(name: string) {
    const declaration = new RegExp('static const char ' + name + '\\[\\]\\s*=((?:\\s*"[^"]*")+);').exec(source);
    assert.ok(declaration, name);
    return [...declaration[1].matchAll(/"([^"]*)"/g)].map(match => match[1]).join('');
  }
  const doc = v2Fixture();
  const { lookup_count: _, book_title: _title, ...baseVocab } = doc.vocab[0];
  const upgradedBase = validateNativeSync({
    format_version: 2, source_platform: 'web', exported_at: stamp,
    vocab: [baseVocab],
    reading_progress: doc.reading_progress
  });
  withDb(':memory:', db => {
    db.exec(sql('WDStateSchema'));
    db.prepare('INSERT INTO vocab VALUES (?,?,?,?,?,?,?)').run(...Object.values(baseVocab));
    db.prepare('INSERT INTO reading_progress VALUES (?,?,?,?,?)').run(...Object.values(doc.reading_progress[0]));
    const upgrade = () => {
      db.exec('BEGIN IMMEDIATE');
      if (!db.prepare('PRAGMA table_info(vocab)').all().some(row => row.name === 'lookup_count')) {
        db.exec(sql('WDLookupMigration'));
      }
      if (!db.prepare('PRAGMA table_info(vocab)').all().some(row => row.name === 'book_title')) db.exec(sql('WDTitleMigration'));
      db.exec(sql('WDExtensionSchema'));
      db.exec('COMMIT');
    };
    const read = () => validateNativeSync({
      format_version: 2, source_platform: 'web', exported_at: stamp,
      vocab: db.prepare('SELECT * FROM vocab').all(),
      reading_progress: db.prepare('SELECT * FROM reading_progress').all(),
      folders: db.prepare('SELECT * FROM folders').all(),
      book_meta: db.prepare('SELECT * FROM book_meta').all(),
      vocab_events: db.prepare('SELECT * FROM vocab_events').all(),
      reading_sessions: db.prepare('SELECT * FROM reading_sessions').all(),
      bookmarks: db.prepare('SELECT * FROM bookmarks').all()
    });
    upgrade();
    assert.deepEqual(read(), upgradedBase);
    const statement=source.match(/"INSERT OR REPLACE INTO vocab \(word_key,rating,context_sentence,[\s\S]*?\)",\s+@\[key, rating/);
    assert.ok(statement);
    const insert=db.prepare([...statement[0].matchAll(/"([^"]+)"/g)].map(m=>m[1]).join(''));
    const original=doc.vocab[0];
    for(const title of ['Source 来源',null]){
      insert.run(original.word_key,original.rating,original.context_sentence,bookA,0,2,original.updated_at,title);
      assert.equal(read().vocab[0].book_title,'Source 来源');
    }
    assert.equal(db.prepare('PRAGMA user_version').get()?.user_version,1);
    db.prepare('UPDATE vocab SET lookup_count=7,book_title=NULL,book_id=?,chapter_index=?,char_offset=?')
      .run(original.book_id,original.chapter_index,original.char_offset);
    for (const name of ['folders', 'book_meta', 'vocab_events', 'reading_sessions', 'bookmarks'] as const) {
      const values = Object.values(doc[name][0]);
      db.prepare('INSERT INTO ' + name + ' VALUES (' + values.map(() => '?').join(',') + ')').run(...values);
    }
    upgrade();
    assert.equal(db.prepare('PRAGMA integrity_check').get()?.integrity_check, 'ok');
    assert.deepEqual(parseNativeSync(serializeNativeSync(read())), doc);
  });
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
