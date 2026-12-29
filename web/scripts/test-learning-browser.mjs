// Run with the dev server, independent Chromium context and synthetic data only.
import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { sampleBook } from './fixture.mjs';
import { validate } from '../../shared/learning-v3.mjs';

const browser=await chromium.launch(process.env.BROWSER_CHANNEL==='bundled'?{}:{channel:process.env.BROWSER_CHANNEL||'chrome'});
try {
  const page=await browser.newPage();
  page.setDefaultTimeout(15000);
  const errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.route('**/public/data/coca20000.json',r=>r.fulfill({json:{dog:{lemma:'dog',level:3,rank:123,definition:'狗'}}}));
  await page.route('**/public/data/frequency.json',r=>r.fulfill({json:{dog:123}}));
  await page.goto(process.env.APP_URL||'http://127.0.0.1:3000');
  await page.getByText('No books yet').waitFor();
  const seeded=await page.evaluate(async()=>{
    const {WordDrizzleDB,restoreMigrationBackup}=await import('/services/db.ts');
    const {makeTerm}=await import('/services/learning.ts');
    const name='browser-migration-fixture';
    await new Promise((resolve,reject)=>{
      const req=indexedDB.open(name,40);
      req.onerror=()=>reject(req.error);
      req.onupgradeneeded=()=>{
        const old=req.result;
        const stores={books:['id',true],vocab:['id',true],settings:['id',false],annotations:['id',true],
          vocabEvents:['id',true],readingSessions:['id',true],bookmarks:['id',true],pending:['word',false],ratings:['word',false]};
        for(const [table,[keyPath,autoIncrement]] of Object.entries(stores))old.createObjectStore(table,{keyPath,autoIncrement});
        req.transaction.objectStore('books').add({id:1,hash:'fixture-hash',title:'旧书',lastCfi:'old-location',data:new Uint8Array([1,2,3]).buffer});
        req.transaction.objectStore('vocab').add({id:1,word:'CAFÉ',status:'learning',level:3,rating:'3',contextSentence:'甲😀 | 乙',bookId:1,lookupCount:2,updatedAt:0});
        req.transaction.objectStore('vocab').add({id:2,word:'take off',status:'learning',level:1,rating:'1',contextSentence:'unknown source'});
        req.transaction.objectStore('pending').add({word:'cafe\u0301',count:3});
        req.transaction.objectStore('bookmarks').add({id:1,bookId:1,cfi:'bookmark'});
        req.transaction.objectStore('settings').add({id:'default',readerTheme:'paper'});
        req.transaction.objectStore('vocabEvents').add({id:1,word_key:'CAFÉ',new_rating:'3',created_at:0});
      };
      req.onsuccess=()=>{req.result.close();resolve();};
    });
    const broken=new WordDrizzleDB(name,async()=>{throw Error('abort synthetic upgrade');});
    let rollback=false;try{await broken.open();}catch{rollback=true;}broken.close();
    const version=await new Promise((resolve,reject)=>{
      const r=indexedDB.open(name);
      r.onerror=()=>reject(r.error);r.onsuccess=()=>{const n=r.result.version;r.result.close();resolve(n);};
    });
    const upgraded=new WordDrizzleDB(name);await upgraded.open();
    const copy=new WordDrizzleDB(name+'-restore');await restoreMigrationBackup(copy,upgraded);
    const cafe=makeTerm('CAFÉ');
    const value={rollback,version,term:cafe,examples:await upgraded.sentences.where('term_id').equals(cafe.id).toArray(),
      count:(await upgraded.lookup_baselines.get(cafe.id)).count,book:await upgraded.books.get(1),
      bookmark:await upgraded.bookmarks.get(1),copy:await copy.terms.toArray(),original:await upgraded.terms.toArray()};
    upgraded.close();copy.close();return value;
  });
  assert.equal(seeded.rollback,true);assert.equal(seeded.version,40);
  assert.equal(seeded.term.id,'0fd6bf23c267e8de0ed60918c18eb8280a070925a745e31de94bc2eaa656f33d');
  assert.equal(seeded.count,3);assert.equal(seeded.examples.length,2);assert.ok(seeded.examples.every(r=>r.source_title===null&&r.created_at_ms===null));
  assert.equal(seeded.book.lastCfi,'old-location');assert.equal(seeded.bookmark.cfi,'bookmark');assert.deepEqual(seeded.copy,seeded.original);

  await page.locator('#epub-upload').setInputFiles({name:'Fixture.epub',mimeType:'application/epub+zip',buffer:await sampleBook()});
  await page.getByText('Fixture',{exact:true}).click();
  const dog=page.frameLocator('iframe').first().locator('[data-word="dog"]');
  await dog.waitFor();await dog.click();
  await page.getByRole('button',{name:'3',exact:true}).click();
  await page.frameLocator('iframe').first().locator('.known-3').waitFor();
  const read=()=>page.evaluate(async()=>await (await import('/services/db.ts')).readLearningRows());
  const before=await read();validate(before);
  assert.equal(before.terms.find(t=>t.text==='dog').kind,'word');
  assert.equal(before.lookup_events.length,1);
  assert.equal(before.rating_events.length,1);
  assert.equal(before.sentences.length,1);
  assert.match(before.sentences[0].text,/dogs walk/);
  await page.getByLabel('Back to library').click();
  await page.evaluate(async()=>{
    const {db}=await import('/services/db.ts');
    const books=await db.books.toArray();await db.books.delete(books[0].id);
  });
  await page.getByText('No books yet').waitFor();
  await page.reload();
  await page.getByRole('button',{name:/Vocab/}).click();
  await page.getByText('dog',{exact:true}).waitFor();
  const after=await read();validate(after);
  assert.deepEqual(after.sentences,before.sentences);
  assert.deepEqual(after.rating_events,before.rating_events);
  assert.deepEqual(after.lookup_events,before.lookup_events);
  assert.deepEqual(errors,[]);
  console.log('Chromium actual IndexedDB rollback/retry/restore and reader lookup/rating/deletion/reopen PASS');
} finally {await browser.close();}
