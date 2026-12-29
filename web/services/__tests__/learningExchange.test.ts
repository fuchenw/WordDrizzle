import 'fake-indexeddb/auto';
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFileSync,readdirSync } from 'node:fs';
import { WordDrizzleDB } from '../db';
import { commitLearningImport, exportLearningJson, listLearningBackups, previewLearningImport, restoreLearningBackup } from '../learningExchange';
import { empty,parse,stringify,merge } from '../learningWire.mjs';
import * as reference from '../../../shared/learning-v3.mjs';
import { formatWordbookYaml,parseWordbookFile } from '../wordbook';
import { makeTerm,makeSentence } from '../learning';
const fixture=(name:string)=>new URL('../../../shared/fixtures/'+name,import.meta.url);
const bytes=(name:string)=>new Uint8Array(readFileSync(fixture(name)));
const text=(name:string)=>readFileSync(fixture(name),'utf8');
const encode=(v:unknown)=>new TextEncoder().encode(typeof v==='string'?v:JSON.stringify(v));

test('strict Web V3 and reference golden bytes, invalid shared vectors and repeated permutations',()=>{
  const a=parse(text('valid/device-a.json')),b=parse(text('valid/device-b.json'));
  const expected=reference.stringify(reference.parse(text('valid/merged.json')));
  assert.equal(stringify(merge(a,b)),expected);assert.equal(stringify(merge(b,a)),expected);
  assert.equal(stringify(merge(merge(a,b),a)),expected);
  for(const file of readdirSync(fixture('valid'))){const raw=text('valid/'+file);assert.equal(stringify(parse(raw)),reference.stringify(reference.parse(raw)));}

  const extra=['{"format_version":2}', '{"format_version":3,"format_version":3}', text('valid/empty.json').replace('3','3e0'),
    text('valid/empty.json').replace('3','3.0'),text('valid/empty.json').replace('3','9007199254740992'),
    text('valid/empty.json').replace('"terms":','"te\\u0072ms":[],"terms":')];
  for(const bad of extra)assert.throws(()=>parse(bad));
});
for(const file of readdirSync(fixture('invalid')))test('strict refusal of shared invalid vector '+file,()=>{
  assert.throws(()=>parse(text('invalid/'+file)));assert.throws(()=>reference.parse(text('invalid/'+file)));
});
test('independent YAML all ratings, phrase/Unicode, comments and rejection of JSON-as-YAML',()=>{
  const words={tea:'1',coffee:'2',cat:'3',dog:'4',river:'5','New York':'w','Cafe\u0301 Noir':'i'} as const;
  const yaml=formatWordbookYaml(words);assert.deepEqual(parseWordbookFile(yaml),words);
  const annotated='\ufeff'+yaml.replace('New York: w',"New York: 'W' # marked").replace('Noir: i','Noir: "I" # ignored').replace(/\n/g,'\r\n');
  assert.deepEqual(parseWordbookFile(annotated),words);
  for(const bad of ['# empty','words:\n tea: 0','words:\n tea: 6','words:\n tea: x','{"format_version":2,"dog":3}','[{"word":"dog","level":3}]'])assert.throws(()=>parseWordbookFile(bad));
  assert.throws(()=>parseWordbookFile('dog: 3','fake.json'));
});
test('all application stores backup/restore, merge order, stale and failure rollback, no-op and local-only fields',async()=>{
  const target=new WordDrizzleDB('exchange-test');
  await target.open();
  const key=await target.books.add({hash:'local-hash',title:'私有合成书',data:new Uint8Array([0,255,17]).buffer,lastCfi:'local-position',addedDate:42});
  await target.settings.put({id:'default',readerTheme:'night',showRuby:false} as any);
  await target.bookmarks.add({bookId:key,cfi:'local-bookmark',title:'here',note:'note',createdAt:0});
  await target.annotations.add({bookId:key,cfiRange:'local-annotation',text:'local phrase',type:'phrase',addedDate:0});
  const local=await exportLearningJson(target);
  const beforeBooks=await target.books.toArray(),beforeBookmarks=await target.bookmarks.toArray(),beforeAnnotations=await target.annotations.toArray();
  const a=bytes('valid/device-a.json'),b=bytes('valid/device-b.json');
  const abandoned=await previewLearningImport(a,target);
  assert.equal(abandoned.totals.added>0,true);assert.equal(await exportLearningJson(target),local);assert.equal((await listLearningBackups(target)).length,0);
  for(const bad of [encode('{"format_version":2}'),new Uint8Array([0xc0,0xaf]),encode('{"format_version":3,"format_version":3}')]){
    await assert.rejects(previewLearningImport(bad,target));assert.equal(await exportLearningJson(target),local);
  }
  await assert.rejects(commitLearningImport(abandoned,target,()=>{throw Error('fail after all writes');}));
  assert.equal(await exportLearningJson(target),local);assert.equal((await listLearningBackups(target)).length,0);
  const imported=await commitLearningImport(abandoned,target);assert.ok(imported.backupId);
  assert.equal(await exportLearningJson(target),reference.stringify(reference.parse(text('valid/device-a.json'))));
  await assert.rejects(commitLearningImport(abandoned,target),/changed after preview/);
  const repeated=await commitLearningImport(await previewLearningImport(a,target),target);
  assert.equal(repeated.backupId,null);assert.equal((await listLearningBackups(target)).length,1);
  const firstDoc=parse(await exportLearningJson(target));
  const doomed=text('valid/device-b.json');const expected=reference.stringify(reference.merge(firstDoc,reference.parse(doomed)));
  // Populate sentence-local location for one tombstoned and one unaffected sentence.
  const tombstoned=parse(text('valid/merged.json')).sentence_deletions[0]?.sentence_id;
  const kept=firstDoc.sentences.find(r=>r.id!==tombstoned)?.id;
  if(tombstoned)await target.sentenceLocations.put({sentence_id:tombstoned,bookId:key,bookHash:'local-hash',cfi:'doomed'});
  if(kept)await target.sentenceLocations.put({sentence_id:kept,bookId:key,bookHash:'local-hash',cfi:'keep'});
  const pending=await previewLearningImport(b,target);
  const quota=()=>{throw new DOMException('synthetic backup quota exhausted','QuotaExceededError');};
  target.exchangeBackupRows.hook('creating',quota);
  await assert.rejects(commitLearningImport(pending,target),/quota/i);
  target.exchangeBackupRows.hook('creating').unsubscribe(quota);
  assert.equal(await exportLearningJson(target),stringify(firstDoc));
  assert.equal((await listLearningBackups(target)).length,1);
  assert.deepEqual(await target.books.toArray(),beforeBooks);
  const second=await commitLearningImport(pending,target);
  assert.equal(await exportLearningJson(target),expected);
  if(tombstoned)assert.equal(await target.sentenceLocations.where('sentence_id').equals(tombstoned).count(),0);
  if(kept)assert.equal(await target.sentenceLocations.where('sentence_id').equals(kept).count(),1);
  assert.deepEqual(await target.books.toArray(),beforeBooks);assert.deepEqual(await target.bookmarks.toArray(),beforeBookmarks);assert.deepEqual(await target.annotations.toArray(),beforeAnnotations);
  assert.equal((await target.settings.get('default')).readerTheme,'night');
  assert.ok(!expected.includes('local-hash')&&!expected.includes('local-position')&&!expected.includes('私有合成书'));
  target.close();await target.open();assert.equal(await exportLearningJson(target),expected);
  const count=(await listLearningBackups(target)).length;
  await assert.rejects(restoreLearningBackup(second.backupId,target,()=>{throw Error('restore failure');}));
  assert.equal(await exportLearningJson(target),expected);assert.equal((await listLearningBackups(target)).length,count);
  await restoreLearningBackup(second.backupId,target);
  assert.equal(await exportLearningJson(target),stringify(firstDoc));
  if(tombstoned)assert.equal(await target.sentenceLocations.where('sentence_id').equals(tombstoned).count(),1);
  assert.deepEqual(await target.books.toArray(),beforeBooks);
  await restoreLearningBackup(imported.backupId,target);assert.equal(await exportLearningJson(target),local);
  assert.deepEqual(await target.books.toArray(),beforeBooks);assert.equal((await target.settings.get('default')).readerTheme,'night');
  const swapped=new WordDrizzleDB('exchange-reverse');await swapped.open();
  await commitLearningImport(await previewLearningImport(b,swapped),swapped);
  await commitLearningImport(await previewLearningImport(a,swapped),swapped);
  assert.equal(await exportLearningJson(swapped),expected);
  target.close();swapped.close();await target.delete();await swapped.delete();
});
test('conflicting immutable event IDs fail the preview without touching current state',async()=>{
  const target=new WordDrizzleDB('exchange-collision');await target.open();
  const term=makeTerm('test');
  const row={id:'a'.repeat(32),term_id:term.id,at_ms:0,rating:'1',kind:'rating'};
  const a={...empty(),terms:[term],rating_events:[row]};
  await commitLearningImport(await previewLearningImport(encode(a),target),target);
  const before=await exportLearningJson(target),count=(await listLearningBackups(target)).length;
  await assert.rejects(previewLearningImport(encode({...a,rating_events:[{...row,rating:'2'}]}),target),/identity collision/);
  assert.equal(await exportLearningJson(target),before);assert.equal((await listLearningBackups(target)).length,count);
  target.close();await target.delete();
});
