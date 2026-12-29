// Actual Settings file picker/preview/merge/export using isolated Chromium profiles.
// For ticket 13: input files as positional arguments; optional absolute output
// path via V3_EXPORT_PATH receives the actual download bytes (not a generated fixture).
import assert from 'node:assert/strict';
import { readFile,writeFile } from 'node:fs/promises';
import { chromium } from 'playwright';
import { parse,stringify,merge,empty } from '../../shared/learning-v3.mjs';
const paths=process.argv.slice(2);
const files=paths.length?paths:[new URL('../../shared/fixtures/valid/device-a.json',import.meta.url),new URL('../../shared/fixtures/valid/device-b.json',import.meta.url)];
const payloads=await Promise.all(files.map(async f=>await readFile(f)));
const docs=payloads.map(p=>parse(new TextDecoder('utf-8',{fatal:true}).decode(p)));
const expected=stringify(docs.reduce(merge,empty()));
const browser=await chromium.launch(process.env.BROWSER_CHANNEL==='bundled'?{}:{channel:process.env.BROWSER_CHANNEL||'chrome'});
try{
  async function exercise(order,first){
    const page=await browser.newPage();page.setDefaultTimeout(15000);
    const errors=[];page.on('pageerror',err=>errors.push(err.message));
    await page.goto(process.env.APP_URL||'http://127.0.0.1:3000');
    await page.getByText('No books yet').waitFor();
    const before=await page.evaluate(async()=>{
      const {db}=await import('/services/db.ts');
      const bookId=await db.books.add({hash:'local-only-hash',title:'本机合成书',data:new Uint8Array([1,255,42]).buffer,lastCfi:'local-only-position',addedDate:123});
      await db.bookmarks.add({bookId,cfi:'local-only-mark',title:'marker',note:'local-only-note',createdAt:1});
      await db.settings.put({id:'default',readerTheme:'night',showRuby:false});
      return {books:(await db.books.toArray()).map(b=>({...b,data:Array.from(new Uint8Array(b.data))})),bookmarks:await db.bookmarks.toArray(),settings:await db.settings.get('default')};
    });
    await page.getByText('Data',{exact:true}).click();
    const input=page.locator('input[accept=".json,application/json"]'),exportButton=page.getByText('Export Learning Records (JSON)');
    const upload=(data)=>input.setInputFiles({name:'fixture.json',mimeType:'application/json',buffer:data});
    async function download(){
      const [file]=await Promise.all([page.waitForEvent('download'),exportButton.click()]);
      return await readFile(await file.path());
    }
    const initial=await download();assert.equal(String(initial),stringify(empty()));
    if(first){
      await upload(Buffer.from('{"format_version":2}'));await page.getByText(/only version 3 accepted/).waitFor();
      await upload(Buffer.from([0xc0,0xaf]));await page.getByText(/Invalid UTF-8/).waitFor();
      await upload(payloads[order[0]]);await page.getByText(/Preview Merge/).waitFor();
      await page.getByRole('button',{name:'Cancel',exact:true}).click();
      assert.deepEqual(await download(),initial);
      assert.equal(await page.evaluate(async()=>await (await import('/services/db.ts')).db.exchangeBackupHeaders.count()),0);
    }
    for(const [i,index] of order.entries()){
      await upload(payloads[index]);await page.getByText(/Preview Merge/).waitFor();
      await page.getByText('Confirm & Merge').click();
      await page.getByText(/Verified full local backup saved|already merged/).waitFor();
      if(i===order.length-1){
        await page.reload();await page.getByText('Data',{exact:true}).click();
      }
    }
    const result=await download();assert.equal(String(result),expected);
    // Same file again must not produce an extra backup/event.
    const counts=()=>page.evaluate(async()=>await (await import('/services/db.ts')).db.exchangeBackupHeaders.count());
    const n=await counts();
    await upload(payloads[order[0]]);await page.getByText(/Preview Merge/).waitFor();
    await page.getByText('Confirm & Merge').click();await page.getByText(/already merged/).waitFor();
    assert.equal(await counts(),n);assert.deepEqual(await download(),result);
    const after=await page.evaluate(async()=>{
      const {db}=await import('/services/db.ts');
      return {books:(await db.books.toArray()).map(b=>({...b,data:Array.from(new Uint8Array(b.data))})),bookmarks:await db.bookmarks.toArray(),settings:await db.settings.get('default')};
    });
    assert.deepEqual(after.books,before.books);assert.deepEqual(after.bookmarks,before.bookmarks);
    assert.equal(after.settings.readerTheme,before.settings.readerTheme);assert.equal(after.settings.showRuby,before.settings.showRuby);
    assert.ok(!String(result).includes('local-only')&&!String(result).includes('本机合成书'));
    assert.deepEqual(errors,[]);
    await page.close();return result;
  }
  const forward=await exercise(payloads.map((_,i)=>i),true);
  const backward=await exercise(payloads.map((_,i)=>i).reverse(),false);
  assert.deepEqual(forward,backward);
  if(process.env.V3_EXPORT_PATH)await writeFile(process.env.V3_EXPORT_PATH,forward,{flag:'wx'});
  console.log('Actual Settings V3 imports, cancel/refusal, reopen, duplicate, reverse order and real export bytes PASS');
} finally{await browser.close();}
