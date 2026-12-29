import type { Transaction } from 'dexie';
import { db, refreshLearningCompatibility, type WordDrizzleDB } from './db';
import { compareLearningEvents, learningTables, newEventId, type LearningRows } from './learning';
import { LIMIT, parse, stringify, merge, validate, currentRatings } from './learningWire.mjs';

type TableName=typeof learningTables[number];
type Counts={ added:number;updated:number;skipped:number;conflicts:number;removed:number };
export type ImportPreview={ base:string; incoming:string; merged:string; counts:Record<TableName,Counts>; totals:Counts };
export type BackupHeader={ id:string;createdAt:number;counts:Record<string,number>;reason:'merge'|'restore' };
export type BackupRow={backupId:string;table:string;ordinal:number;key:any;value:any};
const backupStores=['exchangeBackupHeaders','exchangeBackupRows'];
const allDataTables=(target:WordDrizzleDB)=>target.tables.map(t=>t.name).filter(n=>!backupStores.includes(n)).sort();
const rowKey=(table:TableName,row:any)=>table==='lookup_baselines'?row.term_id:table==='sentence_deletions'?row.sentence_id:row.id;
const emptyCounts=():Counts=>({added:0,updated:0,skipped:0,conflicts:0,removed:0});
async function readRows(tx:Transaction):Promise<LearningRows> {
  const rows={format_version:3} as LearningRows;
  for(const table of learningTables)(rows[table] as any)=await tx.table(table).toArray();
  return validate(rows) as LearningRows;
}
export async function exportLearningJson(target=db) {
  return target.transaction('r',learningTables.map(n=>target.table(n)),async tx=>stringify(await readRows(tx)));
}
function decode(bytes:ArrayBuffer|Uint8Array){
  if(bytes.byteLength>LIMIT)throw new Error('JSON exceeds 16 MiB');
  try{return new TextDecoder('utf-8',{fatal:true}).decode(bytes);}catch{throw new Error('Invalid UTF-8 JSON');}
}
function preview(local:LearningRows,incoming:LearningRows):ImportPreview {
  const merged=merge(local,incoming) as LearningRows;
  const counts={} as Record<TableName,Counts>,totals=emptyCounts();
  for(const table of learningTables){
    const old=new Map(local[table].map(r=>[rowKey(table,r),r] as const)),final=new Map(merged[table].map(r=>[rowKey(table,r),r] as const));
    const count=counts[table]=emptyCounts();
    for(const row of incoming[table]){
      const id=rowKey(table,row),before=old.get(id),after=final.get(id);
      if(before&&JSON.stringify(before)!==JSON.stringify(row))count.conflicts++;
      if(!after)count.skipped++;
      else if(!before)count.added++;
      else if(JSON.stringify(before)!==JSON.stringify(after))count.updated++;
      else count.skipped++;
    }
    for(const id of old.keys())if(!final.has(id))count.removed++;
  }
  // Concurrent independent rating events are retained; report differing current
  // ratings as resolved conflicts even when their event IDs do not collide.
  const localRatings=currentRatings(local),incomingRatings=currentRatings(incoming);
  for(const [term,event] of incomingRatings){
    const prior=localRatings.get(term);
    if(prior&&prior.rating!==event.rating)counts.rating_events.conflicts++;
  }
  const favoriteWinners=(rows:LearningRows)=>{const map=new Map<string,LearningRows['favorite_events'][number]>();
    for(const event of rows.favorite_events){const prior=map.get(event.sentence_id);if(!prior||compareLearningEvents(prior,event)<0)map.set(event.sentence_id,event);}return map;};
  const localFav=favoriteWinners(local);
  for(const [id,event] of favoriteWinners(incoming))if(localFav.has(id)&&localFav.get(id).favorite!==event.favorite)counts.favorite_events.conflicts++;
  for(const c of Object.values(counts))for(const k of Object.keys(totals) as (keyof Counts)[])totals[k]+=c[k];
  return {base:stringify(local),incoming:stringify(incoming),merged:stringify(merged),counts,totals};
}
export async function previewLearningImport(bytes:ArrayBuffer|Uint8Array,target=db):Promise<ImportPreview> {
  // Parse and validate before opening a write transaction or constructing any backup.
  const incoming=parse(decode(bytes)) as LearningRows;
  return target.transaction('r',learningTables.map(n=>target.table(n)),async tx=>preview(await readRows(tx),incoming));
}

// The application's structured clone values are primitive/array/plain object,
// ArrayBuffer/typed-array, or Date. Unknown data types fail closed; never
// claim a restorable backup if an unfamiliar local record cannot be verified.
function same(a:any,b:any):boolean {
  if(Object.is(a,b))return true;
  if(a===null||b===null||typeof a!=='object'||typeof b!=='object')return false;
  if(a instanceof Date||b instanceof Date)return a instanceof Date&&b instanceof Date&&a.getTime()===b.getTime();
  if(a instanceof ArrayBuffer||b instanceof ArrayBuffer){
    if(!(a instanceof ArrayBuffer&&b instanceof ArrayBuffer)||a.byteLength!==b.byteLength)return false;
    const x=new Uint8Array(a),y=new Uint8Array(b);return x.every((v,i)=>v===y[i]);
  }
  if(ArrayBuffer.isView(a)||ArrayBuffer.isView(b)){
    if(!(ArrayBuffer.isView(a)&&ArrayBuffer.isView(b))||a.constructor!==b.constructor||a.byteLength!==b.byteLength)return false;
    const x=new Uint8Array(a.buffer,a.byteOffset,a.byteLength),y=new Uint8Array(b.buffer,b.byteOffset,b.byteLength);
    return x.every((v,i)=>v===y[i]);
  }
  if(Array.isArray(a)&&Array.isArray(b)&&a.length!==b.length)return false;
  if(Array.isArray(a)!==Array.isArray(b)||![Object.prototype,null,Array.prototype].includes(Object.getPrototypeOf(a))||
    ![Object.prototype,null,Array.prototype].includes(Object.getPrototypeOf(b)))return false;
  const keys=Object.keys(a);return keys.length===Object.keys(b).length&&keys.every(k=>Object.hasOwn(b,k)&&same(a[k],b[k]));
}
const batchSize=(name:string)=>name==='books'||name==='migrationBackup'?1:16;
async function capture(tx:Transaction,names:string[],reason:BackupHeader['reason']) {
  const id=newEventId(),counts:Record<string,number>=Object.create(null);
  const rows=tx.table('exchangeBackupRows');
  for(const name of names){
    const source=tx.table(name),keys=await source.toCollection().primaryKeys();
    counts[name]=keys.length;
    const size=batchSize(name);
    for(let offset=0;offset<keys.length;offset+=size){
      const part=keys.slice(offset,offset+size),values=await source.bulkGet(part);
      const chunk=values.map((value,i)=>({backupId:id,table:name,ordinal:offset+i,key:part[i],value}));
      await rows.bulkAdd(chunk);
      const checked=await rows.bulkGet(chunk.map(r=>[id,name,r.ordinal]));
      if(!same(chunk,checked))throw new Error('Local backup verification failed; no changes saved');
    }
    if(await rows.where('[backupId+table]').equals([id,name]).count()!==counts[name])throw new Error('Local backup incomplete');
  }
  const header={id,createdAt:Date.now(),counts,reason};
  await tx.table('exchangeBackupHeaders').add(header);
  if(!same(header,await tx.table('exchangeBackupHeaders').get(id)))throw new Error('Local backup header verification failed');
  return header as BackupHeader;
}
export async function listLearningBackups(target=db):Promise<BackupHeader[]>{
  return target.exchangeBackupHeaders.orderBy('createdAt').reverse().toArray();
}
export async function commitLearningImport(plan:ImportPreview,target=db,afterWrite?:()=>void) {
  const incoming=parse(plan.incoming) as LearningRows;
  const names=allDataTables(target);
  return target.transaction('rw',[...names,...backupStores].map(n=>target.table(n)),async tx=>{
    const local=await readRows(tx);
    if(stringify(local)!==plan.base)throw new Error('Learning data changed after preview. Select the file again.');
    const checked=preview(local,incoming);
    if(checked.merged!==plan.merged)throw new Error('Preview no longer matches the merge. Select the file again.');
    if(checked.merged===checked.base)return {backupId:null,counts:checked.totals};
    const backup=await capture(tx,names,'merge'); // same transaction; failed backup or merge rolls back all.
    const merged=parse(checked.merged) as LearningRows;
    for(const name of learningTables){
      const table=tx.table(name);await table.clear();await table.bulkAdd(merged[name]);
    }
    for(const {sentence_id} of merged.sentence_deletions)await tx.table('sentenceLocations').where('sentence_id').equals(sentence_id).delete();
    await refreshLearningCompatibility(tx,merged);
    if(afterWrite)afterWrite(); // deterministic rollback gate in isolated tests
    if(stringify(await readRows(tx))!==checked.merged)throw new Error('Merge verification failed');
    return {backupId:backup.id,counts:checked.totals};
  });
}
// Explicit full restore only, never called because of parse or merge failure.
// Save a verified undo snapshot first. Historical backups themselves remain
// outside snapshots (otherwise recursive backups grow exponentially).
export async function restoreLearningBackup(id:string,target=db,afterWrite?:()=>void){
  const names=allDataTables(target);
  return target.transaction('rw',[...names,...backupStores].map(n=>target.table(n)),async tx=>{
    const header=await tx.table('exchangeBackupHeaders').get(id) as BackupHeader|undefined;
    if(!header||!same(Object.keys(header.counts).sort(),names))throw new Error('Local backup missing or incompatible');
    const rows=tx.table('exchangeBackupRows');
    for(const name of names){
      if(await rows.where('[backupId+table]').equals([id,name]).count()!==header.counts[name])throw new Error('Local backup incomplete');
    }
    const undo=await capture(tx,names,'restore');
    for(const name of names){
      const table=tx.table(name);await table.clear();
      const size=batchSize(name);
      for(let start=0;start<header.counts[name];start+=size){
        const entries=await rows.bulkGet(Array.from({length:Math.min(size,header.counts[name]-start)},(_,i)=>[id,name,start+i]));
        if(entries.some(r=>!r))throw new Error('Local backup incomplete');
        await table.bulkAdd(entries.map(r=>r.value));
        const verified=await table.bulkGet(entries.map(r=>r.key));
        if(!same(verified,entries.map(r=>r.value)))throw new Error('Restored rows did not match backup');
      }
    }
    await readRows(tx); // canonical consistency; no export or network involved
    if(afterWrite)afterWrite();
    return {undoBackupId:undo.id};
  });
}
