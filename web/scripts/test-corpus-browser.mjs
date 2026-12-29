import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import JSZip from 'jszip';
import {chromium} from 'playwright';
import {sampleBook} from './fixture.mjs';

const options=process.env.BROWSER_CHANNEL==='bundled'?{}:{channel:process.env.BROWSER_CHANNEL||'chrome'};
const browser=await chromium.launch(options);
const hash=parts=>{const h=createHash('sha256');for(const p of parts){const b=Buffer.from(p);h.update(String(b.length)+':');h.update(b);}return h.digest('hex');};
const page=await browser.newPage();page.setDefaultTimeout(18000);
const errors=[];page.on('pageerror',error=>{errors.push(error.message);console.error(error);});
await page.addInitScript(()=>{Object.defineProperty(window,'speechSynthesis',{value:undefined,configurable:true});});
await page.route('**/public/data/coca20000.json',r=>r.fulfill({json:{dog:{lemma:'dog',level:3,rank:150,definition:'犬'}}}));
await page.route('**/public/data/frequency.json',r=>r.fulfill({json:{dog:12,dogs:6001}}));
const store=async body=>{
  const zip=await JSZip.loadAsync(await sampleBook(body));
  return zip.generateAsync({type:'nodebuffer',compression:'STORE'});
};
const shared='The dogs walk along the river. A small boat moves slowly under the bridge.';
const first=await store(shared+' End A.');
const altered=await store('The cats walk along the river. A small boat moves slowly under the bridge. End C.');
const second=await store(shared+' End B.');
assert.equal(first.length,altered.length);assert.notDeepEqual(first,altered);
const title='dog';
async function upload(name,buffer){
 await page.locator('#epub-upload').setInputFiles({name:name+'.epub',mimeType:'application/epub+zip',buffer});
 await page.getByText(name,{exact:true}).waitFor();
}
async function selectBook(name){
 await page.getByText(name,{exact:true}).click();const frame=page.frameLocator('iframe').first();
 await frame.locator('[data-word="dog"]').waitFor();return frame;
}
async function recordWord(frame,rate=true){
 await frame.locator('[data-word="dog"]').click();
 if(rate)await page.getByRole('button',{name:'3',exact:true}).click();
 else await page.getByRole('button',{name:'3',exact:true}).click();
}
const article=()=>page.locator('article').filter({has:page.locator('strong').getByText(title,{exact:true})});
const card=name=>article().locator('[data-corpus-card]').filter({hasText:'Source: '+name});
async function vocab(){
 await page.getByRole('button',{name:/Vocab/}).click();
 await article().getByText('Examples',{exact:true}).click();
}
async function readTable(name){
 return page.evaluate(name=>new Promise((ok,no)=>{const open=indexedDB.open('OpenDialectDB');open.onerror=no;open.onsuccess=()=>{
 const db=open.result;const r=db.transaction(name).objectStore(name).getAll();r.onsuccess=()=>{ok(r.result);db.close();};r.onerror=no;
 };}),name);
}
async function deleteBook(name){
 page.once('dialog',d=>d.accept());
 await page.getByText(name,{exact:true}).locator('xpath=ancestor::div[contains(@class,"group")][1]').getByRole('button',{name:/delete/i}).click();
 await page.getByText(name,{exact:true}).waitFor({state:'detached'});
}
try{
 await page.goto(process.env.APP_URL||'http://127.0.0.1:4173');
 await upload('Alpha',first);
 let frame=await selectBook('Alpha');
 await recordWord(frame);await frame.locator('[data-word="dog"].known-3').waitFor();
 await recordWord(frame); // Same term/source/sentence must not add a card.
 // Select an actual phrase from the rendered document.
 await frame.locator('p').evaluate(p=>{
   const words=p.querySelectorAll('rb');const range=document.createRange();
   range.setStart(words[6].firstChild,0);range.setEnd(words[13].firstChild,words[13].textContent.length);
   const sel=window.getSelection();sel.removeAllRanges();sel.addRange(range);
 });
 await page.getByRole('heading',{name:'A small boat moves slowly under the bridge'}).waitFor();
 await page.getByRole('button',{name:'2',exact:true}).click();
 await page.getByRole('button',{name:'›',exact:true}).click();
 await frame.getByText('Evening',{exact:true}).waitFor();
 await page.getByLabel('Back to library').click();
 await upload('Beta',second);frame=await selectBook('Beta');await recordWord(frame);
 await page.getByLabel('Back to library').click();await vocab();
 await card('Alpha').getByRole('button',{name:'Return to original ↗'}).waitFor();
 await card('Beta').getByRole('button',{name:'Return to original ↗'}).waitFor();
 assert.equal(await article().locator('[data-corpus-card]').count(),2);
 assert.equal(await card('Alpha').getByRole('button',{name:'▶ Sentence'}).isDisabled(),true);
 await card('Alpha').getByText('Local English voice unavailable',{exact:true}).waitFor();
 const locations=await readTable('sentenceLocations');assert.ok(locations.every(x=>/^[a-f0-9]{64}$/.test(x.bookHash)&&x.cfi.startsWith('epubcfi(')));
 assert.equal(locations.length,3); // two word sources, one phrase
 const phrase=page.locator('article').filter({has:page.locator('strong').getByText('a small boat moves slowly under the bridge',{exact:true})});
 await phrase.getByText('Examples',{exact:true}).click();
 await phrase.getByRole('button',{name:'Return to original ↗'}).waitFor();
 await card('Alpha').getByRole('button',{name:'☆ Favorite'}).click();
 await card('Alpha').getByRole('button',{name:'★ Favorited'}).waitFor();
 await page.reload();await vocab();await card('Alpha').getByRole('button',{name:'★ Favorited'}).waitFor();
 // Under the same local ID and metadata, replace just the EPUB bytes.
 // Revalidation on click must detect it even if the shown button is stale.
 const replaceBytes=async bytes=>page.evaluate(({name,bytes})=>new Promise((ok,no)=>{
  const r=indexedDB.open('OpenDialectDB');r.onerror=no;r.onsuccess=()=>{
   const db=r.result;const tx=db.transaction('books','readwrite');const store=tx.objectStore('books');
   const q=store.index('title').get(name);q.onsuccess=()=>{const old=q.result;old.data=new Uint8Array(bytes).buffer;store.put(old);};
   tx.oncomplete=()=>{db.close();ok();};tx.onerror=no;
  };
 }),{name:'Alpha',bytes:[...bytes]});
 await card('Alpha').getByRole('button',{name:'Return to original ↗'}).waitFor();
 await replaceBytes(altered);
 await card('Alpha').getByRole('button',{name:'Return to original ↗'}).click();
 await card('Alpha').getByText('The local source or position is no longer available.').waitFor();
 assert.equal(await card('Alpha').getByRole('button',{name:'Return to original ↗'}).count(),0);
 await replaceBytes(first);await page.reload();await vocab();
 // Verified actual navigation to the original reader.
 await card('Alpha').getByRole('button',{name:'Return to original ↗'}).click();
 await page.frameLocator('iframe').first().locator('[data-word="dog"]').waitFor();
 await page.frameLocator('iframe').first().getByText('Morning',{exact:true}).waitFor();
 await page.getByLabel('Back to library').click();
 await article().waitFor(); // returned to vocabulary
 await page.getByRole('button',{name:'Library',exact:true}).click();
 await deleteBook('Alpha');
 // Import a same-name, same-size different edition. It must not revive the old anchor.
 await upload('Alpha',altered);
 await vocab();await card('Alpha').getByRole('button',{name:'★ Favorited'}).waitFor();
 await card('Beta').getByRole('button',{name:'Return to original ↗'}).waitFor();
 assert.equal(await card('Alpha').getByRole('button',{name:'Return to original ↗'}).count(),0);
 // A pre-migration filename-size record with identical bytes is reused,
 // not duplicated or changed to the new identity during re-import.
 await page.getByRole('button',{name:'Library',exact:true}).click();
 await page.evaluate(size=>new Promise((ok,no)=>{const r=indexedDB.open('OpenDialectDB');r.onerror=no;r.onsuccess=()=>{
  const db=r.result,tx=db.transaction('books','readwrite'),store=tx.objectStore('books');const q=store.index('title').get('Beta');
  q.onsuccess=()=>{const old=q.result;old.hash='Beta.epub-'+size;store.put(old);};tx.oncomplete=()=>{db.close();ok();};tx.onerror=no;
 };}),second.length);
 const duplicate=page.waitForEvent('dialog');await page.locator('#epub-upload').setInputFiles({name:'Beta.epub',mimeType:'application/epub+zip',buffer:second});
 const dialog=await duplicate;assert.match(dialog.message(),/already exists/);await dialog.accept();
 assert.equal((await readTable('books')).filter(book=>book.title==='Beta').length,1);
 await vocab();await card('Beta').getByRole('button',{name:'Return to original ↗'}).waitFor();
 // Independent source-less card created through synthetic database fixture.
 await page.evaluate(({term,id})=>new Promise((ok,no)=>{const r=indexedDB.open('OpenDialectDB');r.onerror=no;r.onsuccess=()=>{
  const db=r.result;const tx=db.transaction('sentences','readwrite');tx.objectStore('sentences').add({id,term_id:term,text:'A dog with no known source.',source_title:null,created_at_ms:1});
  tx.oncomplete=()=>{db.close();ok();};tx.onerror=no;
 };}),{term:hash(['wd3/term','word','dog']),id:hash(['wd3/sentence',hash(['wd3/term','word','dog']),'A dog with no known source.','0',''])});
 await page.reload();await vocab();
 await card('Not recorded').waitFor();assert.equal(await card('Not recorded').getByRole('button',{name:'Return to original ↗'}).count(),0);
 page.once('dialog',d=>d.accept());await card('Alpha').getByRole('button',{name:'Delete example'}).click();await card('Alpha').waitFor({state:'detached'});
 await page.reload();await vocab();assert.equal(await card('Alpha').count(),0);
 await card('Beta').waitFor();await card('Not recorded').waitFor();
 assert.equal((await readTable('sentence_deletions')).length,1);
 assert.deepEqual(errors,[]);
 console.log('PASS: two sources and duplicate, phrase, no voice/source, verified CFI, favorites and deletions on reopen, same-name same-size replacement denied');
}finally{await browser.close();}
