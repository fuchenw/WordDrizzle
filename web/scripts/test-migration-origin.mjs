// Synthetic end-to-end migration check. The old checkout must already have a production build.
// Never loads or writes the owner's files or browser profile.
import assert from 'node:assert/strict';
import { mkdir, mkdtemp, copyFile, cp, symlink, rm, writeFile } from 'node:fs/promises';
import { spawn } from 'node:child_process';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';
import { sampleBook } from './fixture.mjs';

assert.ok(process.argv[2], 'Usage: node scripts/test-migration-origin.mjs OLD_WEB_CHECKOUT');
const oldRoot = resolve(process.argv[2]);
const newRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const port = Number(process.env.MIGRATION_TEST_PORT || 43183);
const url = 'http://127.0.0.1:' + port;
const temp = await mkdtemp(join(tmpdir(), 'wd-web-migration-'));
const staged = join(temp, 'web');
const name = 'stardict-concise-bing-2.4.2';
const dictionary = join(name, name);
const options = process.env.BROWSER_CHANNEL === 'bundled' ? {} : { channel: process.env.BROWSER_CHANNEL || 'chrome' };

async function start(root) {
  const p = spawn(process.execPath, [join(root, 'node_modules/vite/bin/vite.js'), 'preview',
    '--host', '127.0.0.1', '--port', String(port), '--strictPort'], { cwd: root, stdio: 'inherit' });
  active = p;
  for (let i = 0; i < 80; i++) {
    if (p.exitCode !== null) throw new Error('Preview process exited: ' + p.exitCode);
    try { if ((await fetch(url)).ok) return; } catch {}
    await new Promise(r => setTimeout(r, 250));
  }
  throw new Error('Preview readiness timeout');
}
let active, browser;
async function stop() {
  if (!active) return;
  const p = active;
  active = undefined;
  if (p.exitCode === null) {
    await new Promise((ok) => { p.once('close', ok); p.kill(); });
  }
}
async function put(root, name, data) {
  const path = join(root, 'public', name);
  await mkdir(dirname(path), {recursive: true});
  await writeFile(path, data);
}
async function data(root, prefix) {
  await put(root, 'data/coca20000.json', JSON.stringify({
    dog: {lemma:'dog', level:3, rank:12345, definition:'犬'},
    river: {lemma:'river', level:4, rank:876, definition:'河'}
  }));
  await put(root, 'data/frequency.json', JSON.stringify({dog:12,dogs:6001,river:876}));
  const entries = ['dog', 'river'].map(word => [word, Buffer.from(prefix + ' ' + word)]);
  const bytes = [], idx = [];
  let offset = 0;
  for (const [word, value] of entries) {
    const entry = Buffer.alloc(8);
    entry.writeUInt32BE(offset); entry.writeUInt32BE(value.length, 4);
    idx.push(Buffer.from(word+'\0'), entry);
    bytes.push(value); offset += value.length;
  }
  await put(root, dictionary+'.idx', Buffer.concat(idx));
  await put(root, dictionary+'.dict', Buffer.concat(bytes));
}
try {
  await mkdir(staged);
  await cp(join(newRoot, 'dist'), join(staged, 'dist'), { recursive: true });
  for (const name of ['vite.config.ts', 'constants.ts', 'types.ts', 'package.json'])
    await copyFile(join(newRoot, name), join(staged, name));
  await symlink(join(newRoot, 'node_modules'), join(staged, 'node_modules'), 'junction');
  // Isolated legacy assets: actual ranged StarDict + COCA files, never production data.
  await data(temp, 'legacy');
  await put(temp, 'data/private-export.json', '{}');
  browser = await chromium.launch(options);
  const context = await browser.newContext();
  let page = await context.newPage();
  page.setDefaultTimeout(12000);
  const read = () => page.evaluate(async () => {
    const db = await new Promise((ok, no) => {
      const r = indexedDB.open('OpenDialectDB'); r.onsuccess = () => ok(r.result); r.onerror = no;
    });
    try {
      const readRows = name => new Promise((ok,no) => {
        const r=db.transaction(name).objectStore(name).getAll();r.onsuccess=()=>ok(r.result);r.onerror=no;
      });
      const serializeBook=b=>({...b,data:Array.from(new Uint8Array(b.data))});
      const [books,ratings,bookmarks,settings]=await Promise.all(['books','ratings','bookmarks','settings'].map(readRows));
      const result={version:db.version,books:books.map(serializeBook),ratings,bookmarks,settings};
      if(db.objectStoreNames.contains('migrationBackup')){
        const [backups,terms,sentences,events]=await Promise.all(['migrationBackup','terms','sentences','rating_events'].map(readRows));
        result.backupBooks=backups.filter(row=>row.table==='books').map(row=>serializeBook(row.row));
        result.backupRatings=backups.filter(row=>row.table==='ratings').map(row=>row.row);
        result.backupBookmarks=backups.filter(row=>row.table==='bookmarks').map(row=>row.row);
        result.terms=terms;result.sentences=sentences;result.events=events;
      }
      return result;
    } finally { db.close(); }
  });

  await start(oldRoot);
  await page.route('**/public/data/coca20000.json', r => r.fulfill({json:{dog:{lemma:'dog',level:3,rank:12345,definition:'犬'}}}));
  await page.route('**/public/data/frequency.json', r => r.fulfill({json:{dog:12,dogs:6001}}));
  await page.goto(url);
  await page.locator('#epub-upload').setInputFiles({name:'Migration.epub',mimeType:'application/epub+zip',buffer:await sampleBook()});
  await page.getByText('Migration', {exact:true}).click();
  let frame = page.frameLocator('iframe').first();
  await frame.locator('[data-word="dog"]').click();
  await page.getByRole('button', {name:'3', exact:true}).click();
  await frame.locator('.known-3').waitFor();
  await page.getByRole('button',{name:'›',exact:true}).click();
  await frame.getByText('Evening',{exact:true}).waitFor();
  await page.getByTitle('Toggle bookmark').click();
  await page.getByText('Bookmarks',{exact:true}).click();
  await page.getByPlaceholder('Note').fill('synthetic chapter two');
  await page.getByText('Close',{exact:true}).click();
  let before;
  for (let i=0;i<40;i++) {
    before=await read();
    if (before.books[0]?.lastCfi && before.bookmarks[0]?.note==='synthetic chapter two' &&
        before.ratings.some(x=>x.word==='dog' && x.rating==='3')) break;
    await new Promise(r=>setTimeout(r,100));
  }
  assert.ok(before.books[0]?.lastCfi);
  assert.equal(before.bookmarks[0]?.note,'synthetic chapter two');
  assert.ok(before.ratings.some(x=>x.word==='dog' && x.rating==='3'));
  await page.close();
  await stop();

  await start(staged);
  page=await context.newPage(); page.setDefaultTimeout(12000);
  await page.goto(url);
  await page.getByText('Migration',{exact:true}).click();
  frame=page.frameLocator('iframe').first();
  await frame.getByText('Evening',{exact:true}).waitFor();
  const after=await read();
  // 18 tests the *actual* old main release rather than only the 03 folder
  // move. Dexie v4 -> v6 is now intended; the complete old bytes/keys and
  // original bookmark/CFI must survive both normal storage and backup.
  assert.equal(before.version,40);assert.equal(after.version,60);
  assert.deepEqual(after.books,before.books);
  assert.deepEqual(after.ratings,before.ratings);
  assert.deepEqual(after.bookmarks,before.bookmarks);
  assert.deepEqual(after.settings,before.settings);
  assert.deepEqual(after.backupBooks,before.books);
  assert.deepEqual(after.backupRatings,before.ratings);
  assert.deepEqual(after.backupBookmarks,before.bookmarks);
  const dogTerm=after.terms.find(t=>t.text==='dog');
  assert.ok(dogTerm);
  assert.ok(after.events.some(e=>e.term_id===dogTerm.id&&e.rating==='3'));
  assert.ok(after.sentences.some(e=>e.term_id===dogTerm.id&&e.source_title==='Migration'&&e.text==='The dogs walk along the river.'));
  await page.getByText('Bookmarks',{exact:true}).click();
  assert.equal(await page.getByPlaceholder('Note').inputValue(),'synthetic chapter two');
  await page.getByText('Close',{exact:true}).click();
  await page.getByRole('button',{name:'‹',exact:true}).click();
  await frame.locator('[data-word="dog"].known-3').waitFor();
  for (const word of ['dog','river']) {
    const [response] = await Promise.all([page.waitForResponse(r=>r.url().endsWith('.dict')),frame.locator('[data-word="'+word+'"]').click()]);
    assert.equal(response.status(),206);
    assert.equal((await response.body()).toString(),'legacy '+word);
    await page.getByText('词频 #'+({'dog':6001,'river':876}[word]),{exact:true}).waitFor();
    await page.getByRole('button',{name:'3',exact:true}).click();
  }
  // Independently exercise the existing local-dictionary browser entrypoint
  // against the same generated assets and the production preview.
  await new Promise((ok, no) => {
    const p = spawn(process.execPath, [join(newRoot, 'scripts/test-local-dictionary.mjs')], {
      cwd: newRoot, env: { ...process.env, APP_URL: url }, stdio: 'inherit'
    });
    p.once('error', no);
    p.once('close', code => code === 0 ? ok() : no(new Error('Local dictionary test exited '+code)));
  });
  assert.equal((await fetch(url+'/public/data/private-export.json')).status,404);
  // A partial install fails closed; adding the second file selects the new pair.
  await put(staged, dictionary+'.idx', Buffer.from('incomplete'));
  assert.equal((await fetch(url+'/public/'+dictionary+'.dict')).status,404);
  await data(staged,'modern');
  const modern=await fetch(url+'/public/'+dictionary+'.dict',{headers:{Range:'bytes=0-9'}});
  assert.equal(modern.status,206); assert.equal(await modern.text(),'modern dog');
  console.log('PASS: same-origin actual v4 to v6 upgrade; original bytes, rating, bookmark, CFI and migration backup preserved; V3 corpus migrated; real ranged legacy dictionary; new pair preference; partial pair and private export denied');
} finally {
  await browser?.close();
  await stop();
  await rm(temp,{recursive:true,force:true});
}
