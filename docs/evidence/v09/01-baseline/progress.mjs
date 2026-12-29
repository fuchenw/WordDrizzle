import assert from 'node:assert/strict';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
const root=process.argv[2];
const {chromium}=await import(pathToFileURL(resolve(root,'node_modules/playwright/index.mjs')));
const {sampleBook}=await import(pathToFileURL(resolve(root,'scripts/fixture.mjs')));
const b=await chromium.launch();try{
 const p=await b.newPage();p.setDefaultTimeout(12000);
 const cfi=()=>p.evaluate(()=>new Promise((ok,no)=>{const r=indexedDB.open('OpenDialectDB');r.onerror=no;r.onsuccess=()=>{const db=r.result;const q=db.transaction('books').objectStore('books').getAll();q.onsuccess=()=>{ok(q.result[0]?.lastCfi);db.close()};q.onerror=no;};}));
 await p.goto(process.env.APP_URL);await p.locator('#epub-upload').setInputFiles({name:'Progress.epub',mimeType:'application/epub+zip',buffer:await sampleBook()});
 await p.getByText('Progress',{exact:true}).click();await p.frameLocator('iframe').first().locator('h1').filter({hasText:'Morning'}).waitFor(); const first=await cfi();
 await p.getByRole('button',{name:'›',exact:true}).click();
 await p.frameLocator('iframe').first().getByText('Evening',{exact:true}).waitFor();let second=await cfi();for(let i=0;i<25&&second===first;i++){await new Promise(r=>setTimeout(r,100));second=await cfi()}
 assert.ok(second&&first!==second);await p.reload();await p.getByText('Progress',{exact:true}).click();await p.frameLocator('iframe').first().getByText('Evening',{exact:true}).waitFor();assert.equal(await cfi(),second);console.log('PASS: chapter two rendered again after app reload; saved EPUB CFI exactly equal');
}finally{await b.close();}
