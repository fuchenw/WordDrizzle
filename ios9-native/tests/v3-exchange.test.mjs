import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync,readdirSync} from 'node:fs';
import {DatabaseSync} from 'node:sqlite';
import {parse,merge,stringify,lookupTotals,readingTotals} from '../../shared/learning-v3.mjs';
const root=new URL('../../shared/fixtures/',import.meta.url);
const get=n=>readFileSync(new URL(n,root),'utf8');
const native=readFileSync(new URL('../Sources/WDV3Exchange.m',import.meta.url),'utf8');
const storage=readFileSync(new URL('../Sources/WDLearningStore.m',import.meta.url),'utf8');
test('shared V3 fixture convergence, lookup/reading dedup, rejected files',()=>{
 const a=parse(get('valid/device-a.json')),b=parse(get('valid/device-b.json')),gold=parse(get('valid/merged.json'));
 assert.equal(stringify(merge(a,b)),stringify(gold));
 assert.equal(stringify(merge(b,a)),stringify(gold));
 assert.equal(stringify(merge(gold,a)),stringify(gold));
 assert.equal([...lookupTotals(gold).values()].reduce((a,b)=>a+b,0),10);
 assert.equal([...readingTotals(gold).values()].reduce((a,b)=>a+b.duration_ms,0),62000);
 for(const f of readdirSync(new URL('invalid/',root)))assert.throws(()=>parse(get('invalid/'+f)));
});
test('actual native learning DDL accepts golden, canceled replace preserves prior SQLite data',()=>{
 const db=new DatabaseSync(':memory:');
 const sql=[...storage.match(/static const char WDL3Schema\[\]\s*=([\s\S]*?);\n/)[1].matchAll(/"([^"]*)"/g)].map(x=>x[1]).join('');
 db.exec(sql);db.exec("CREATE TABLE reading_progress(book_id TEXT,anchor INTEGER);INSERT INTO reading_progress VALUES('local',9);CREATE TABLE bookmarks(id TEXT);INSERT INTO bookmarks VALUES('local');");
 const insert=doc=>{
  for(const [table,rows] of Object.entries(doc)){
   if(table==='format_version')continue;db.exec('DELETE FROM wd3_'+table);
   for(const row of rows){const keys=Object.keys(row);db.prepare('INSERT INTO wd3_'+table+'('+keys.join(',')+') VALUES('+keys.map(()=>'?').join(',')+')').run(...Object.values(row).map(x=>typeof x==='boolean'?+x:x));}
  }
 };
 const a=parse(get('valid/device-a.json')),b=parse(get('valid/merged.json'));
 insert(a);db.exec('BEGIN IMMEDIATE');insert(b);db.exec('ROLLBACK');
 assert.equal(db.prepare('SELECT count(*) n FROM wd3_reading_events').get().n,a.reading_events.length);
 db.exec('BEGIN IMMEDIATE');insert(b);db.exec('COMMIT');assert.equal(db.prepare('SELECT count(*) n FROM wd3_reading_events').get().n,b.reading_events.length);
 assert.equal(db.prepare('SELECT anchor FROM reading_progress').get().anchor,9);
 assert.equal(db.prepare('SELECT count(*) n FROM bookmarks').get().n,1);db.close();
});
test('native production paths wire same strict codec through preview and transaction',()=>{
 const exchange=readFileSync(new URL('../Sources/WDExchange.m',import.meta.url),'utf8');
 const inbox=readFileSync(new URL('../Sources/WDWiFiTransferInbox.m',import.meta.url),'utf8');
 const db=readFileSync(new URL('../Sources/WDStorage.m',import.meta.url),'utf8');
 assert.ok(native.includes('expected==count')&&native.includes('9007199254740991ULL-d')&&native.includes('CFBooleanGetTypeID'));
 assert.ok(exchange.includes('WDV3Parse(data,error)')&&exchange.includes('WDV3Plan(local,incoming,error)')&&!exchange.includes('WDDocument(')&&!exchange.includes('importWithError:'));
 assert.ok(inbox.includes('previewLearningImportWithError:')&&inbox.includes('applyImportPlan:_learningPlan'));
 const txn=db.slice(db.indexOf('applyLearningPlan:'),db.indexOf('+ (BOOL)updateRating:'));
 assert.ok(txn.indexOf('BEGIN IMMEDIATE')<txn.indexOf('WDLearningBackup'));
 assert.ok(txn.indexOf('WDLearningBackup')<txn.indexOf('WDLearningReplace')&&txn.includes('ROLLBACK'));
});
