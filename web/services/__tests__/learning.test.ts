import 'fake-indexeddb/auto';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { test } from 'node:test';
import Dexie from 'dexie';
import { WordDrizzleDB, db, deleteLearningSentence, readLearningRows, readLearningVocab, recordLookup,
  restoreMigrationBackup, saveLearningSentence,setLearningFavorite,syncWordVocabStatus } from '../db';
import { makeTerm, makeSentence, legacyEventId, sha256Parts, sha256Bytes } from '../learning';
import { splitLearningReading } from '../reading';
import { makeTerm as referenceTerm, makeSentence as referenceSentence, legacyEventId as referenceLegacy,
  validate as validateV3 } from '../../../shared/learning-v3.mjs';

const oldSchema={
 books:'++id,&hash,title,lastCfi,addedDate',vocab:'++id,&word,level,status,addedDate,bookId,[status+level],[bookId+status],rating,updatedAt,lookupCount',
 settings:'id',annotations:'++id,bookId,cfiRange,type,addedDate,[bookId+type]',vocabEvents:'++id,word_key,created_at',
 readingSessions:'++id,date_key',bookmarks:'++id,bookId,&[bookId+cfi]',pending:'word',ratings:'word'
};
async function seed(name:string) {
  const old=new Dexie(name);old.version(4).stores(oldSchema);
  await old.table('books').put({id:7,hash:'book-hash',title:'合成书',lastCfi:'orig',data:new Uint8Array([1,2]).buffer});
  await old.table('annotations').put({id:1,bookId:7,cfiRange:'original',type:'phrase'});
  await old.table('bookmarks').put({id:1,bookId:7,cfi:'bookmark',note:'preserve'});
  await old.table('settings').put({id:'default',knownWords:{'separate':'w'},readerTheme:'night'});
  await old.table('vocab').bulkAdd([
    {word:'CAFÉ',rating:'3',status:'learning',level:3,bookId:7,contextSentence:'One 😀. | Two 茶.',lookupCount:4,updatedAt:0},
    {word:'take off',rating:'2',status:'learning',level:2,contextSentence:'No known source.',lookupCount:1},
    {word:'mystery',status:'unknown',level:0,contextSentence:'Keep |   ',lookupCount:0},
    {word:'old book',rating:'w',status:'known',level:0,bookId:7,contextSentence:'Distinct.'},
  ]);
  await old.table('ratings').put({word:'CAFÉ',rating:'5',stamp:10});
  await old.table('pending').put({word:'cafe\u0301',count:7});
  await old.table('pending').put({word:'looked up',count:2});
  await old.table('vocabEvents').bulkAdd([{word_key:'CAFÉ',new_rating:'3',created_at:0},{word_key:'CAFÉ',new_rating:'3',created_at:0}]);
  await old.table('readingSessions').add({date_key:'2026-12-21',duration_sec:0,chars_read:4});
  old.close();
}
test('canonical Unicode identities match reference, including SHA framing and long UTF8',()=>{
  for(const raw of ['CAFÉ','cafe\u0301',' Take\u00a0OFF ','中文😀','a'.repeat(1024),'Ä Ö ß']) {
    const term=makeTerm(raw);assert.deepEqual(term,referenceTerm(raw));
    for(const text of ['A 😀 café, 茶。',' a\n b ','汉😀'.repeat(8000)])
      assert.deepEqual(makeSentence(term.id,text,'第一本'),referenceSentence(term.id,text,'第一本'));
  }
  const parts=['00','null','1','rating'];
  assert.equal(legacyEventId('rating_events',parts,3),referenceLegacy('rating_events',parts,3));
  assert.notEqual(sha256Parts('ab','c'),sha256Parts('a','bc'));
});
test('transactional v4 migration rollback then retry, restorable snapshot and independent legacy rows',async()=>{
  const name='wd09-transaction-test';
  await seed(name);
  const broken=new WordDrizzleDB(name,async()=>{throw Error('test rollback');});
  await assert.rejects(broken.open());broken.close();
  const old=new Dexie(name);old.version(4).stores(oldSchema);await old.open();
  assert.equal(old.verno,4);assert.equal(await old.table('books').count(),1);assert.equal(await old.table('vocab').count(),4);old.close();
  const recovered=new WordDrizzleDB(name);await recovered.open();
  assert.equal(await recovered.terms.count(),6);
  const cafe=makeTerm('café');
  assert.equal((await recovered.lookup_baselines.get(cafe.id)).count,7);
  const examples=await recovered.sentences.where('term_id').equals(cafe.id).toArray();
  assert.deepEqual(examples.map(r=>r.text).sort(),['One 😀.','Two 茶.']);
  assert.ok(examples.every(r=>r.source_title===null&&r.created_at_ms===null));
  assert.equal((await recovered.sentences.where('term_id').equals(makeTerm('old book').id).first()).source_title,'合成书');
  assert.equal((await recovered.sentences.where('term_id').equals(makeTerm('mystery').id).first()).text,'Keep |   ');
  const events=await recovered.rating_events.where('term_id').equals(cafe.id).toArray();
  assert.equal(events.length,3);assert.equal(new Set(events.map(e=>e.id)).size,3);
  assert.equal(events.filter(e=>e.at_ms===0).length,2);
  assert.equal((await recovered.reading_events.toArray())[0].chars_read,4);
  assert.equal((await recovered.books.get(7)).lastCfi,'orig');
  assert.equal((await recovered.bookmarks.get(1)).note,'preserve');
  assert.equal((await recovered.annotations.get(1)).cfiRange,'original');
  assert.equal((await recovered.settings.get('default')).readerTheme,'night');
  assert.ok(await recovered.legacyAmbiguities.count()>=2);
  const copy=new WordDrizzleDB(name+'-restore');await restoreMigrationBackup(copy,recovered);
  assert.deepEqual(await copy.terms.toArray(),await recovered.terms.toArray());
  assert.deepEqual(await copy.rating_events.toArray(),await recovered.rating_events.toArray());
  assert.deepEqual(await copy.books.toArray(),await recovered.books.toArray());
  await assert.rejects(restoreMigrationBackup(recovered,recovered));
  await assert.rejects(restoreMigrationBackup(copy,recovered));
  const snapshot=await recovered.rating_events.toArray();recovered.close();await recovered.open();
  assert.deepEqual(await recovered.rating_events.toArray(),snapshot);
  copy.close();recovered.close();await Dexie.delete(name);await Dexie.delete(name+'-restore');
});
test('live API events and sentence identity persist through book deletion, favorite/deletion and reopen',async()=>{
  await db.open();assert.equal(await db.terms.count(),0);
  const id=await db.books.add({title:'Book',hash:'bookhash',data:new ArrayBuffer(0),lastCfi:'orig',addedDate:1});
  await recordLookup(' New Phrase ',{context:'First context.',bookId:id,bookHash:'1'.repeat(64),sourceCfi:'source-cfi1',cfi:'cfi1'});
  await syncWordVocabStatus('new phrase','3',{context:'Second context.',bookId:id,bookHash:'1'.repeat(64),sourceCfi:'source-cfi2',cfi:'cfi2'});
  await syncWordVocabStatus('new phrase','3');
  const rows=await readLearningRows();validateV3(rows);
  assert.equal(rows.terms.length,1);assert.equal(rows.sentences.length,2);assert.equal(rows.lookup_events.length,1);assert.equal(rows.rating_events.length,2);
  assert.equal(rows.lookup_baselines.length,0);
  assert.equal(new Set(rows.rating_events.map(r=>r.id)).size,2);
  assert.equal(await db.sentenceLocations.count(),2);
  assert.equal((await db.sentenceLocations.toArray())[0].bookHash,'1'.repeat(64));
  assert.ok((await db.sentenceLocations.toArray()).every(l=>l.cfi.startsWith('source-cfi')));
  await db.books.delete(id);
  const view=await readLearningVocab();assert.equal(view[0].learningSentences.length,2);assert.equal(view[0].lookupCount,1);
  const first=rows.sentences[0];await setLearningFavorite(first.id,true);await deleteLearningSentence(first.id);
  await assert.rejects(saveLearningSentence('new phrase',{context:first.text,bookTitle:'Book'}),/already deleted/);
  const next=await readLearningRows();validateV3(next);assert.equal(next.sentences.length,1);assert.equal(next.favorite_events.length,0);assert.equal(next.sentence_deletions.length,1);
  db.close();await db.open();assert.deepEqual(await readLearningRows(),next);
  db.close();await Dexie.delete('OpenDialectDB');
});
test('reading exact duration and characters split at civil midnight and offset transition',()=>{
  const start=Date.parse('2026-12-31T15:59:59Z');
  const pieces=splitLearningReading(start,start+2000,3,()=>480);
  assert.deepEqual(pieces.map(p=>[p.day,p.duration_ms,p.chars_read]),[['2026-12-31',1000,1],['2027-01-01',1000,2]]);
  const shifted=splitLearningReading(1000,4000,5,t=>t<2500?0:60);
  assert.deepEqual(shifted.map(p=>[p.utc_offset_min,p.duration_ms,p.chars_read]),[[0,1500,2],[60,1500,3]]);
});

test('binary EPUB SHA-256 fallback hashes exact bytes, not name or length',()=>{
  const a=new Uint8Array([0,1,128,255,7]),b=new Uint8Array([0,1,128,255,8]);
  assert.equal(sha256Bytes(a),createHash('sha256').update(a).digest('hex'));
  assert.equal(sha256Bytes(b),createHash('sha256').update(b).digest('hex'));
  assert.notEqual(sha256Bytes(a),sha256Bytes(b));
});
