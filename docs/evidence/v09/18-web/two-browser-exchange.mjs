// 18 Web-only acceptance: two true isolated Chromium contexts export real
// files and exchange them via actual Settings UI. Never claims iOS execution.
import { chromium } from '../../../../web/node_modules/playwright/index.mjs';
import { sampleBook } from '../../../../web/scripts/fixture.mjs';
import { parse,stringify,merge } from '../../../../shared/learning-v3.mjs';
import { readFile,writeFile,mkdir } from 'node:fs/promises';
import { join,resolve } from 'node:path';
import { createHash } from 'node:crypto';
import assert from 'node:assert/strict';
const output=resolve(process.argv[2]||'');assert.ok(process.argv[2],'Provide new synthetic output dir');
await mkdir(output);
const browser=await chromium.launch(process.env.BROWSER_CHANNEL==='bundled'?{}:{channel:process.env.BROWSER_CHANNEL||'chrome'});
const url=process.env.APP_URL||'http://127.0.0.1:4173';
const errors=[];
const snapshot=page=>page.evaluate(()=>new Promise((ok,no)=>{
 const open=indexedDB.open('OpenDialectDB');open.onerror=no;open.onsuccess=async()=>{
   const db=open.result;
   try{
     const read=name=>new Promise((resolve,reject)=>{const q=db.transaction(name).objectStore(name).getAll();
       q.onsuccess=()=>resolve(q.result);q.onerror=reject;});
     const [books,bookmarks,settings]=await Promise.all(['books','bookmarks','settings'].map(read));
     const prefs=settings[0]||{};
     ok({books:books.map(b=>({...b,data:[...new Uint8Array(b.data)]})),bookmarks,
       prefs:{readerTheme:prefs.readerTheme,showRuby:prefs.showRuby,speechAccent:prefs.speechAccent}});
   }catch(e){no(e)}finally{db.close();}
 };
}));
async function make(label,theme){
 const context=await browser.newContext(),page=await context.newPage();
 page.setDefaultTimeout(18000);page.on('pageerror',e=>errors.push(e.message));
 await page.route('**/public/data/coca20000.json',r=>r.fulfill({json:{dog:{lemma:'dog',level:3,rank:123,definition:'犬'}}}));
 await page.route('**/public/data/frequency.json',r=>r.fulfill({json:{dog:123}}));
 await page.goto(url);await page.getByText('No books yet').waitFor();
 await page.locator('#epub-upload').setInputFiles({name:label+'.epub',mimeType:'application/epub+zip',buffer:await sampleBook('The dog reads a book. '+label+'.')});
 await page.getByText(label,{exact:true}).click();
 const frame=page.frameLocator('iframe').first();
 await frame.getByText('Morning',{exact:true}).waitFor();
 await page.getByRole('button',{name:'›',exact:true}).click();
 await frame.getByText('Evening',{exact:true}).waitFor();
 await page.getByTitle('Toggle bookmark').click();
 await page.getByText('Bookmarks',{exact:true}).click();
 await page.getByPlaceholder('Note').fill('local '+label);
 await page.getByText('Close',{exact:true}).click();
 await page.getByText('Aa',{exact:true}).click();await page.getByLabel('Theme').selectOption(theme);
 await page.getByText('Close',{exact:true}).click();
 await page.getByLabel('Back to library').click();
 await page.getByText(label,{exact:true}).waitFor();
 const local=await snapshot(page);
 assert.equal(local.books.length,1);assert.equal(local.bookmarks[0]?.note,'local '+label);assert.equal(local.prefs.readerTheme,theme);
 await page.getByText('Data',{exact:true}).click();
 return {page,local,context};
}
async function upload(peer,bytes){
 const page=peer.page;
 await page.locator('input[accept=".json,application/json"]').setInputFiles({name:'peer.json',mimeType:'application/json',buffer:bytes});
 await page.getByText(/Preview Merge/).waitFor();await page.getByText('Confirm & Merge').click();
 await page.getByText(/Verified full local backup saved|already merged/).waitFor();
}
async function download(peer,file){
 const page=peer.page;
 const [d]=await Promise.all([page.waitForEvent('download'),page.getByText('Export Learning Records (JSON)').click()]);
 const bytes=await readFile(await d.path());await writeFile(join(output,file),bytes,{flag:'wx'});return bytes;
}
try{
 const a=await make('browser-A-only','paper'),b=await make('browser-B-only','night');
 const inputA=await readFile(new URL('../../../../shared/fixtures/valid/device-a.json',import.meta.url));
 const inputB=await readFile(new URL('../../../../shared/fixtures/valid/device-b.json',import.meta.url));
 await upload(a,inputA);await upload(b,inputB);
 const preA=await download(a,'actual-browser-A-before.json'),preB=await download(b,'actual-browser-B-before.json');
 assert.equal(String(preA),stringify(merge(parse(String(preA)),parse(String(inputA)))));
 assert.equal(String(preB),stringify(merge(parse(String(preB)),parse(String(inputB)))));
 // Send each actual peer download to the other isolated browser.
 await upload(a,preB);await upload(b,preA);
 const postA=await download(a,'actual-browser-A-after-B.json'),postB=await download(b,'actual-browser-B-after-A.json');
 const expected=stringify(merge(parse(String(preA)),parse(String(preB))));
 assert.equal(String(postA),expected);assert.equal(String(postB),expected);
 await upload(a,postB);await upload(b,postA);
 const repeatA=await download(a,'actual-browser-A-repeat.json'),repeatB=await download(b,'actual-browser-B-repeat.json');
 assert.equal(String(repeatA),expected);assert.equal(String(repeatB),expected);
 for(const peer of [a,b]){
   await peer.page.reload();await peer.page.getByText('Data',{exact:true}).click();
   assert.deepEqual(await snapshot(peer.page),peer.local);
 }
 assert.deepEqual(errors,[]);
 const digest=createHash('sha256').update(postA).digest('hex');
 console.log('PASS: two actual Chromium profiles, real exported files exchanged in both directions and repeated; canonical SHA256 '+digest+'; book bytes/progress/bookmarks/theme remain local (Web only)');
}finally{await browser.close();}
