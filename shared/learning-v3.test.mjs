import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, readdirSync } from 'node:fs';
import { empty, makeTerm, makeSentence, newEventId, legacyEventId, parse, validate, stringify, merge, liveSentences, currentRatings, lookupTotals, readingTotals } from './learning-v3.mjs';
const load=(name)=>parse(readFileSync(new URL('fixtures/valid/'+name+'.json',import.meta.url),'utf8'));
test('all checked-in fixtures validate or reject as declared',()=>{
  for(const n of readdirSync(new URL('fixtures/valid',import.meta.url))) parse(readFileSync(new URL('fixtures/valid/'+n,import.meta.url),'utf8'));
  for(const n of readdirSync(new URL('fixtures/invalid',import.meta.url))) assert.throws(()=>parse(readFileSync(new URL('fixtures/invalid/'+n,import.meta.url),'utf8')),n);
});
test('canonical Unicode/UTF-8 hash framing independent of locale',()=>{
  const t=makeTerm(' CAFE\u0301\t ');
  const independent=createHash('sha256').update('8:wd3/term4:word5:café','utf8').digest('hex');
  assert.equal(t.id,independent); assert.equal(t.text,'café');
  assert.equal(makeTerm('TAKE\u00a0 OFF').text,'take off');
  assert.equal(makeTerm('中文 😀').kind,'phrase');
  assert.notEqual(makeSentence(t.id,' x ',null).id,makeSentence(t.id,'x',null).id);
  assert.notEqual(makeSentence(t.id,'x','一').id,makeSentence(t.id,'x','二').id);
  assert.notEqual(makeSentence(t.id,'x',null).id,makeSentence(t.id,'x','一').id);
  assert.equal(new Set(Array.from({length:100},newEventId)).size,100);
});
test('golden merge is commutative, idempotent and associative; old same-second history dedup',()=>{
  const a=load('device-a'),b=load('device-b'),gold=load('merged');
  const snapshot=stringify(a);
  assert.deepEqual(merge(a,b),gold);assert.deepEqual(merge(b,a),gold);
  assert.deepEqual(merge(gold,a),gold);assert.deepEqual(merge(gold,b),gold);
  assert.deepEqual(merge(a,merge(a,b)),merge(merge(a,a),b));
  assert.equal(stringify(a),snapshot);
  const term=makeTerm('café');
  assert.equal(lookupTotals(gold).get(term.id),10);
  assert.equal(currentRatings(gold).get(term.id).rating,'1');
  assert.equal(gold.rating_events.length,3);
  assert.deepEqual([...readingTotals(gold).entries()].sort(),[
    ['2026-12-28',{duration_ms:60000,chars_read:20}],['2026-12-29',{duration_ms:1000,chars_read:3}],
    ['2026-12-30',{duration_ms:1000,chars_read:4}]
  ]);
  assert.equal(gold.sentences.length,2); assert.equal(gold.sentence_deletions.length,1);
  assert.equal(liveSentences(gold).find(x=>x.source_title===null).favorite,true);
  assert.equal(liveSentences(gold).find(x=>x.source_title==='第二本').favorite,false);
  assert.equal(stringify(gold).includes('第一本'),false);
});
test('legacy duplicate payload occurrence preserved locally and dedup when shared',()=>{
  const a=empty(),b=empty(),p=['null','2026-12-29','null','1000','1'];
  const row=i=>({id:legacyEventId('reading_events',p,i),at_ms:null,day:'2026-12-29',utc_offset_min:null,duration_ms:1000,chars_read:1});
  a.reading_events=[row(0),row(1)];b.reading_events=[row(0)];
  assert.equal(merge(a,b).reading_events.length,2);
  assert.equal(readingTotals(merge(a,b)).get('2026-12-29').duration_ms,2000);
});
test('malicious and malformed syntax, unknown fields, unsafe sums and reused event ids fail closed',()=>{
  const a=load('device-a'),b=load('device-b');
  const copy=structuredClone(a);copy.rating_events[0].rating='i';
  assert.throws(()=>merge(a,copy),/collision/);
  const other=structuredClone(b);other.lookup_events[0].id=other.rating_events[0].id;
  assert.throws(()=>validate(other),/duplicate event id/);
  const overflow=structuredClone(a);overflow.lookup_baselines[0].count=Number.MAX_SAFE_INTEGER;
  assert.throws(()=>validate(overflow),/aggregate/);
  for(const raw of ['{"format_version":3.0}', '{"format_version":3e0}', '{"format_version":9007199254740993}',
    '{"format_version":3,"format_versi\\u006fn":3}', '[1,]', '{"a":1,}', '['.repeat(14)+']'.repeat(14),
    ' '.repeat(16*1024*1024+1), JSON.stringify({...a,terms:[{...a.terms[0],text:'\ud800'}]}),
    JSON.stringify({...a,terms:[{...a.terms[0],id:a.terms[0].id+'\n'}]}),
    JSON.stringify({...a,terms:[...a.terms,a.terms[0]]})]) assert.throws(()=>parse(raw));
  let touched=false;assert.throws(()=>validate({...a,get terms(){touched=true;return []}}));assert.equal(touched,false);
});
test('standalone tombstone suppresses deleted source permanently; known creation time is deterministic',()=>{
  const a=load('device-a'), s=a.sentences[0],b=empty(),c=empty();
  b.terms=a.terms;b.sentences=[{...s,created_at_ms:3000}];
  c.terms=a.terms;c.sentences=[{...s,created_at_ms:2000}];
  assert.equal(merge(merge(a,b),c).sentences.find(x=>x.id===s.id).created_at_ms,2000);
  const deletion=empty();deletion.sentence_deletions=[{sentence_id:s.id}];
  assert.deepEqual(merge(merge(a,deletion),b),merge(deletion,merge(b,a)));
  assert.ok(!merge(a,deletion).sentences.some(x=>x.id===s.id));
});
test('same-ms migrated snapshot wins historical event, new event wins snapshot',()=>{
  const d=empty(),t=makeTerm('tree');d.terms=[t];
  const row=(id,kind,rating)=>({id,term_id:t.id,at_ms:0,rating,kind});
  d.rating_events=[row('f'.repeat(64),'rating','1'),row('0'.repeat(64),'snapshot','2')];
  assert.equal(currentRatings(validate(d)).get(t.id).rating,'2');
  d.rating_events.push(row('0'.repeat(32),'review','3'));assert.equal(currentRatings(validate(d)).get(t.id).rating,'3');
});

test('legacy zero-second character-only activity survives, empty activity rejected',()=>{
  const d=empty();
  d.reading_events=[{id:'a'.repeat(64),at_ms:null,day:'2026-12-29',utc_offset_min:null,duration_ms:0,chars_read:12}];
  assert.equal(readingTotals(validate(d)).get('2026-12-29').chars_read,12);
  d.reading_events[0].chars_read=0;assert.throws(()=>validate(d),/empty reading/);
});
