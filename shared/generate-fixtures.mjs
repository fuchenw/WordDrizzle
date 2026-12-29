import { writeFileSync } from 'node:fs';
import { empty, makeTerm, makeSentence, merge, validate, legacyEventId } from './learning-v3.mjs';
const a=empty(),b=empty();
const term=makeTerm('  CAFE\u0301\t'),phrase=makeTerm('TAKE\u00a0 OFF'),other=makeTerm('dog');
const s=makeSentence(term.id,'A 😀 café, 茶。','第一本',null);
const s2=makeSentence(term.id,s.text,'第二本',1000);
const s3=makeSentence(phrase.id,'Take off! 锚。',null,null);
const legacy=legacyEventId('reading_events',['null','2026-12-28','null','60000','20'],0);
const now=Date.parse('2026-12-29T15:59:59.000Z');
a.terms=[term,phrase]; b.terms=[term,other];
a.sentences=[s,s3];b.sentences=[{...s,created_at_ms:2000},s2];
a.rating_events=[{id:'1'.repeat(32),term_id:term.id,at_ms:now,rating:'5',kind:'rating'},
  {id:legacyEventId('rating_events',[term.id,String(now),'2','rating'],0),term_id:term.id,at_ms:now,rating:'2',kind:'rating'}];
b.rating_events=[{id:'2'.repeat(32),term_id:term.id,at_ms:now,rating:'1',kind:'review'},
  {id:legacyEventId('rating_events',[term.id,String(now),'2','rating'],0),term_id:term.id,at_ms:now,rating:'2',kind:'rating'}];
a.lookup_baselines=[{term_id:term.id,count:7}];b.lookup_baselines=[{term_id:term.id,count:5}];
a.lookup_events=[{id:'3'.repeat(32),term_id:term.id,at_ms:now,count:1}];
b.lookup_events=[...a.lookup_events,{id:'4'.repeat(32),term_id:term.id,at_ms:now,count:2}];
a.reading_events=[{id:legacy,at_ms:null,day:'2026-12-28',utc_offset_min:null,duration_ms:60000,chars_read:20},
  {id:'5'.repeat(32),at_ms:now,day:'2026-12-29',utc_offset_min:480,duration_ms:1000,chars_read:3}];
b.reading_events=[a.reading_events[0],{id:'6'.repeat(32),at_ms:now+1000,day:'2026-12-30',utc_offset_min:480,duration_ms:1000,chars_read:4}];
a.favorite_events=[{id:'7'.repeat(32),sentence_id:s.id,at_ms:now,favorite:true},
  {id:'9'.repeat(32),sentence_id:s3.id,at_ms:null,favorite:true}];
b.sentence_deletions=[{sentence_id:s.id}];
const out=merge(a,b);
function put(path,data){writeFileSync(new URL('fixtures/'+path,import.meta.url),JSON.stringify(data,null,2)+'\n');}
put('valid/device-a.json',a);put('valid/device-b.json',validate(b));put('valid/merged.json',out);
put('valid/empty.json',empty());
put('invalid/v2.json',{...empty(),format_version:2});
put('invalid/unknown-version.json',{...empty(),format_version:4});
put('invalid/nested-location.json',{...a,sentences:[{...s,location:{book_id:'private',chapter_index:0}}]});
put('invalid/split-day.json',{...a,reading_events:[{...a.reading_events[1],duration_ms:1001}]});
put('invalid/hash.json',{...a,terms:[{...term,id:'0'.repeat(64)},phrase]});
put('invalid/corrupt.json',{...a,rating_events:[{...a.rating_events[0],rating:5}]});
put('invalid/wrong-day.json',{...a,reading_events:[{...a.reading_events[0],day:'2026-02-29'}]});
put('invalid/dangling.json',{...empty(),lookup_events:a.lookup_events});
writeFileSync(new URL('fixtures/invalid/duplicate-key.json',import.meta.url),
  JSON.stringify(empty()).replace('"format_version":3','"format_version":3,"format_versi\\u006fn":3'));
