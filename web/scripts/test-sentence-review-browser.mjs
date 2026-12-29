import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { chromium } from 'playwright';
import { empty,makeTerm,makeSentence,stringify,parse } from '../../shared/learning-v3.mjs';

const browser=await chromium.launch(process.env.BROWSER_CHANNEL==='bundled'?{}:{channel:process.env.BROWSER_CHANNEL||'chrome'});
const page=await browser.newPage();page.setDefaultTimeout(14000);
const stamp=Date.UTC(2026,11,29,9), old=stamp-14*86400000;
const doc=empty(),words=['dog','take off','unknown-source','deletedword','fallbackword'];
for(const word of words)doc.terms.push(makeTerm(word));
const term=word=>makeTerm(word).id;
for(let i=0;i<words.length;i++)doc.rating_events.push({id:(i+1).toString(16).padStart(32,'0'),term_id:term(words[i]),at_ms:old+i,rating:'3',kind:'rating'});
const favorite=makeSentence(term('dog'),'The dogs run along the river.','Book A',old);
const latest=makeSentence(term('dog'),'A dog leaps.','Book B',old+1000);
const phrase=makeSentence(term('take off'),'We take off now.','Book C',old);
const unknown=makeSentence(term('unknown-source'),'The unknown-source appears.',null,old);
const deleted=makeSentence(term('deletedword'),'The deletedword must not return.','Removed Book',old);
doc.sentences.push(favorite,latest,phrase,unknown);
doc.favorite_events.push({id:'a'.repeat(32),sentence_id:favorite.id,at_ms:old,favorite:true});
doc.sentence_deletions.push({sentence_id:deleted.id});
const errors=[];page.on('pageerror',e=>errors.push(e.message));
await page.clock.setFixedTime(new Date(stamp));
await page.route('**/public/data/coca20000.json',r=>r.fulfill({json:{dog:{lemma:'dog',level:3,rank:123,definition:'犬'}}}));
await page.route('**/public/data/frequency.json',r=>r.fulfill({json:{dog:123}}));
const source=page.locator('[data-sentence-review]'),definition=source.locator('[data-review-definition]');
const search=page.getByPlaceholder('Search words, books, examples');
const allDone=()=>page.getByText('No words left in this view.').waitFor();
const start=async word=>{await search.fill(word);await page.getByRole('button',{name:'Self-test',exact:true}).click();await source.waitFor();};
const end=()=>page.getByRole('button',{name:'End quiz',exact:true}).click();
const rows=async()=>page.evaluate(()=>new Promise((ok,no)=>{
  const r=indexedDB.open('OpenDialectDB');r.onerror=no;r.onsuccess=()=>{
    const db=r.result,q=db.transaction('rating_events').objectStore('rating_events').getAll();
    q.onsuccess=()=>{db.close();ok(q.result);};q.onerror=no;
  };
}));
const count=async()=> (await rows()).length;
try{
 await page.goto(process.env.APP_URL||'http://127.0.0.1:4173');
 await page.getByText('No books yet').waitFor();
 await page.getByText('Data',{exact:true}).click();
 await page.locator('input[accept=".json,application/json"]').setInputFiles({name:'review.json',mimeType:'application/json',buffer:Buffer.from(stringify(doc))});
 await page.getByText(/Preview Merge/).waitFor();await page.getByText('Confirm & Merge').click();
 await page.getByText(/Verified full local backup saved/).waitFor();
 await page.getByRole('button',{name:/^Vocab\b/}).click();
 const mode=page.getByLabel('Original sentence first');
 assert.equal(await mode.isChecked(),false); // Old mode remains the default.
 await search.fill('dog');await page.getByRole('button',{name:'Self-test',exact:true}).click();
 await page.getByRole('button',{name:'Show answer · Space'}).waitFor();assert.equal(await source.count(),0);
 await page.keyboard.press('Space');await page.getByText('Examples',{exact:true}).waitFor();await end();
 assert.equal(await count(),5);
 // Dev-only deterministic loading window: delay the real metadata read
 // after it returns, without mocking the DB rows or bypassing the UI handler.
 if(process.env.WD_REVIEW_LOADING_PROBE==='1'){
   await page.evaluate(async()=>{
     const {db}=await import('/services/db.ts');
     const table=db.sentence_deletions;
     const original=table.toCollection.bind(table);
     let first=true;
     table.toCollection=(...args)=>{
       const collection=original(...args),keys=collection.primaryKeys.bind(collection);
       collection.primaryKeys=(...args)=>{
         const actual=keys(...args);
         if(!first)return actual;
         first=false;
         return actual.then(value=>new Promise(resolve=>setTimeout(()=>resolve(value),1800)));
       };
       return collection;
     };
   });
 }
 await mode.check();
 // Different source cards: use favored live original first, no grade before reveal.
 await start('dog');
 if(process.env.WD_REVIEW_LOADING_PROBE==='1'){
   await source.getByText('Loading original sentence…',{exact:true}).waitFor();
   await page.keyboard.press('Space');
   assert.equal(await page.getByRole('button',{name:'End quiz',exact:true}).count(),1);
   assert.equal(await definition.count(),0);
 }
 await source.getByText(favorite.text,{exact:true}).waitFor();await source.getByText('Source: Book A',{exact:true}).waitFor();
 assert.equal(await definition.count(),0);assert.equal(await source.getByRole('button',{name:'3',exact:true}).count(),0);
 await page.keyboard.press('3');assert.equal(await count(),5);
 await source.getByText('Reveal translation · Space',{exact:true}).click();
 await page.getByText('犬',{exact:true}).waitFor();assert.equal(await definition.textContent(),'犬');assert.equal(await count(),5);
 await source.getByText('Skip',{exact:true}).click();await allDone();await end();assert.equal(await count(),5);
 // Same rating is a real new review result exactly once even with a double-click.
 await start('dog');await source.getByText(favorite.text,{exact:true}).waitFor();await page.keyboard.press('Space');await page.getByText('犬',{exact:true}).waitFor();assert.equal(await definition.textContent(),'犬');
 await source.getByRole('button',{name:'3',exact:true}).dblclick();
 await allDone();await end();assert.equal(await count(),6);
 let reviews=(await rows()).filter(row=>row.kind==='review');
 assert.equal(reviews.length,1);assert.equal(reviews[0].term_id,term('dog'));assert.equal(reviews[0].rating,'3');assert.equal(reviews[0].at_ms,stamp);
 // Phrase and unknown source are real stored data; skip writes nothing.
 await start('take off');await source.getByText(phrase.text,{exact:true}).waitFor();await source.getByText('Source: Book C',{exact:true}).waitFor();
 await source.getByText('Skip',{exact:true}).click();await allDone();await end();
 await start('unknown-source');await source.getByText(unknown.text,{exact:true}).waitFor();await source.getByText('Source: Not recorded',{exact:true}).waitFor();
 await source.getByText('Skip',{exact:true}).click();await allDone();await end();
 // Missing and deleted example fall back to the word without fabricating text.
 for(const word of ['deletedword','fallbackword']){
   await start(word);await source.getByText('No matching saved sentence. Word card.',{exact:true}).waitFor();
   assert.equal(await source.locator('[data-review-source-sentence]').count(),0);
   assert.equal(await source.getByText(deleted.text,{exact:true}).count(),0);
   await page.keyboard.press('Space');await definition.waitFor();await source.getByText('Skip',{exact:true}).click();
   await allDone();await end();
 }
 assert.equal(await count(),6);
 await page.reload();await page.getByRole('button',{name:/^Vocab\b/}).click();
 assert.equal(await mode.isChecked(),false);
 await search.fill('dog');await page.getByText('Scheduled',{exact:false}).waitFor();
 await page.getByLabel('Filter',{exact:true}).selectOption('Due');await allDone();
 await page.getByLabel('Filter',{exact:true}).selectOption('All');
 // Verify actual exported canonical wire bytes, not an in-memory expectation.
 await page.getByText('Data',{exact:true}).click();
 const [file]=await Promise.all([page.waitForEvent('download'),page.getByText('Export Learning Records (JSON)').click()]);
 const final=parse(await readFile(await file.path(),'utf8'));
 assert.equal(final.rating_events.length,6);
 reviews=final.rating_events.filter(row=>row.kind==='review');
 assert.equal(reviews.length,1);assert.equal(reviews[0].term_id,term('dog'));assert.equal(reviews[0].rating,'3');assert.equal(reviews[0].at_ms,stamp);
 const unrelated={...final,rating_events:final.rating_events.filter(row=>row.kind!=='review')};
 assert.equal(stringify(unrelated),stringify(doc));assert.deepEqual(errors,[]);
 console.log('PASS: default old, real source/phrase/no-book, reveal/skip zero events, same-value double-click once, deleted/no source fallback, reopened SRS and canonical export');
}finally{await browser.close();}
