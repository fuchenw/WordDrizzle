// Host-side SQLite exercise of the actual Objective-C DDL and canonical IDs.
// The UIKit/CommonCrypto methods themselves are cross-compiled, not run on Linux.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { DatabaseSync, backup } from 'node:sqlite';
import { createHash } from 'node:crypto';
const src=readFileSync(new URL('../Sources/WDLearningStore.m',import.meta.url),'utf8');
const old=readFileSync(new URL('../Sources/WDStorage.m',import.meta.url),'utf8');
function sql(source,name){
 const row=source.match(new RegExp('static const char '+name+'\\[\\]\\s*=([\\s\\S]*?);\\n'));
 // Internal SQL semicolons live in quoted C literals.
 assert.ok(row,name);
 return [...row[1].matchAll(/"([^"]*)"/g)].map(x=>x[1]).join('');
}
function legacy(db){
 db.exec(sql(old,'WDStateSchema'));db.exec(sql(old,'WDLookupMigration'));db.exec(sql(old,'WDTitleMigration'));db.exec(sql(old,'WDExtensionSchema'));
}
function hash(parts){const h=createHash('sha256');for(const p of parts){const b=Buffer.from(p);h.update(String(b.length)+':');h.update(b);}return h.digest('hex');}
const golden=JSON.parse(readFileSync(new URL('../../shared/fixtures/valid/device-a.json',import.meta.url),'utf8'));
test('SHA-256 golden parity of UTF-8 framing; independent known Unicode input',()=>{
 for(const t of golden.terms)assert.equal(hash(['wd3/term',t.kind,t.text]),t.id);
 for(const s of golden.sentences)assert.equal(hash(['wd3/sentence',s.term_id,s.text,s.source_title===null?'0':'1',s.source_title??'']),s.id);
 assert.equal(hash(['wd3/term','word','café']),golden.terms.find(t=>t.text==='café').id);
 assert.ok(src.includes('CC_SHA256_Update(&ctx,head.bytes')&&src.includes('CC_SHA256_Update(&ctx,bytes.bytes'));
});
test('actual native V3 DDL transactional rollback/retry and independent legacy DB backup',async t=>{
 const dir=mkdtempSync(join(tmpdir(),'wd-v3-test-'));t.after(()=>rmSync(dir,{recursive:true,force:true}));
 const path=join(dir,'state.sqlite'), save=join(dir,'backup.sqlite');
 const db=new DatabaseSync(path);legacy(db);
 const book='a'.repeat(64);
 db.prepare("INSERT INTO vocab(word_key,rating,context_sentence,book_id,chapter_index,char_offset,updated_at,lookup_count,book_title) VALUES(?,?,?,?,?,?,?,?,?)")
   .run('take off','3','One | Two',book,0,2,100,7,'Last book');
 db.prepare("INSERT INTO reading_progress VALUES(?,?,?,?,?)").run(book,0,0,2,100);
 db.prepare("INSERT INTO bookmarks VALUES(?,?,?,?,?,?)").run('mark',book,0,2,null,100);
 db.prepare("INSERT INTO pending_lookups VALUES(?,?)").run('dog',2);
 db.exec('BEGIN IMMEDIATE');
 // This reproduces the production lock topology: backup through a separate read connection.
 const read=new DatabaseSync(path,{readOnly:true});await backup(read,save);read.close();
 db.exec(sql(src,'WDL3Schema'));db.exec("INSERT INTO wd3_meta VALUES(3)");db.exec('ROLLBACK');
 assert.equal(db.prepare("SELECT count(*) n FROM sqlite_master WHERE name LIKE 'wd3_%'").get().n,0);
 db.exec('BEGIN IMMEDIATE');db.exec(sql(src,'WDL3Schema'));
 const term=golden.terms.find(x=>x.text==='take off');
 db.prepare("INSERT INTO wd3_terms VALUES(?,?,?)").run(term.id,term.kind,term.text);
 const s=golden.sentences.find(x=>x.term_id===term.id);
 db.prepare("INSERT INTO wd3_sentences VALUES(?,?,?,?,?)").run(s.id,s.term_id,s.text,s.source_title,s.created_at_ms);
 db.exec("INSERT INTO wd3_meta VALUES(3); COMMIT");
 db.exec("DELETE FROM book_meta;"); // same learning data regardless of missing book.
 assert.equal(db.prepare("SELECT count(*) n FROM wd3_sentences").get().n,1);
 assert.equal(db.prepare("SELECT count(*) n FROM reading_progress").get().n,1);
 assert.equal(db.prepare("SELECT count(*) n FROM bookmarks").get().n,1);
 assert.equal(db.prepare("PRAGMA application_id").get().application_id,1464095572);
 assert.equal(db.prepare("PRAGMA user_version").get().user_version,1);
 assert.equal(db.prepare("PRAGMA integrity_check").get().integrity_check,'ok');
 const restored=new DatabaseSync(save,{readOnly:true});
 assert.equal(restored.prepare("SELECT context_sentence FROM vocab").get().context_sentence,'One | Two');
 assert.equal(restored.prepare("SELECT count(*) n FROM sqlite_master WHERE name LIKE 'wd3_%'").get().n,0);
 restored.close();db.close();
});
test('empty v1 database supports V3 schema; raw ambiguity and tombstone are not wire tables',()=>{
 const db=new DatabaseSync(':memory:');legacy(db);db.exec(sql(src,'WDL3Schema'));
 assert.equal(db.prepare('SELECT count(*) n FROM wd3_terms').get().n,0);
 assert.ok(src.includes('wd3_legacy_context')&&src.includes('componentsSeparatedByString:@" | "'));
 const snapshot=src.slice(src.indexOf('NSDictionary *WDLearningSnapshot'),src.indexOf('BOOL WDLearningRecordLookup'));
 assert.ok(!snapshot.includes('wd3_legacy_context')&&!snapshot.includes('wd3_sentence_locations'));
 assert.ok(src.includes('DELETE FROM wd3_sentence_locations')&&src.includes('NOT EXISTS(SELECT 1 FROM wd3_sentence_deletions'));
 db.close();
});
test('native tables retain independent sources, counts, review events and permanent tombstones on reopen',()=>{
 const db=new DatabaseSync(':memory:');legacy(db);db.exec(sql(src,'WDL3Schema'));
 const a=golden;
 for(const [table,rows] of Object.entries(a)){
  if(table==='format_version')continue;
  for(const row of rows){
   const keys=Object.keys(row),val=Object.values(row).map(x=>typeof x==='boolean'?Number(x):x);
   db.prepare('INSERT INTO wd3_'+table+'('+keys.join(', ')+') VALUES('+keys.map(()=>'?').join(',')+')').run(...val);
  }
 }
 const sentence=a.sentences.find(r=>r.source_title==='第一本');
 db.exec('BEGIN IMMEDIATE');
 db.prepare('INSERT INTO wd3_sentence_deletions VALUES(?)').run(sentence.id);
 db.prepare('DELETE FROM wd3_favorite_events WHERE sentence_id=?').run(sentence.id);
 db.prepare('DELETE FROM wd3_sentences WHERE id=?').run(sentence.id);
 db.exec('COMMIT');
 // The exact re-collection conditional used by W3Sentence.
 db.prepare('INSERT OR IGNORE INTO wd3_sentences(id,term_id,text,source_title,created_at_ms) SELECT ?,?,?,?,? WHERE NOT EXISTS(SELECT 1 FROM wd3_sentence_deletions WHERE sentence_id=?)')
  .run(sentence.id,sentence.term_id,sentence.text,sentence.source_title,sentence.created_at_ms,sentence.id);
 assert.equal(db.prepare('SELECT count(*) n FROM wd3_sentences WHERE id=?').get(sentence.id).n,0);
 assert.equal(db.prepare('SELECT count(*) n FROM wd3_sentence_deletions').get().n,1);
 assert.equal(db.prepare('SELECT count(*) n FROM wd3_rating_events').get().n,a.rating_events.length);
 assert.throws(()=>db.prepare('INSERT INTO wd3_lookup_events VALUES(?,?,?,?)').run(a.lookup_events[0].id,a.lookup_events[0].term_id,0,1));
 db.close();
});

test('corpus card query keeps both sources, exact duplicate identity, phrases, no-source, and all historical cards',()=>{
 const db=new DatabaseSync(':memory:');legacy(db);db.exec(sql(src,'WDL3Schema'));
 const word=hash(['wd3/term','word','dog']), phrase=hash(['wd3/term','phrase','take off']);
 for(const [id,kind,text] of [[word,'word','dog'],[phrase,'phrase','take off']])
   db.prepare('INSERT INTO wd3_terms VALUES(?,?,?)').run(id,kind,text);
 const card=(term,text,title)=>hash(['wd3/sentence',term,text,title===null?'0':'1',title??'']);
 const insert=(term,text,title,at=10)=>{const id=card(term,text,title);db.prepare('INSERT OR IGNORE INTO wd3_sentences VALUES(?,?,?,?,?)').run(id,term,text,title,at);return id};
 const sentence='The dog runs.';
 const first=insert(word,sentence,'Book A'), second=insert(word,sentence,'Book B'), absent=insert(word,sentence,null);
 assert.equal(insert(word,sentence,'Book A',30),first);
 const phraseID=insert(phrase,'We take off now.','Book A');
 for(let i=0;i<200;i++) insert(word,'Historical dog sentence '+i+'.','Book A',null);
 const scope=src.slice(src.indexOf('NSArray *WDLearningSentences'),src.indexOf('BOOL WDLearningFavorite'));
 const readSQL=[...scope.matchAll(/"([^"]*)"/g)].map(x=>x[1]);
 const query=scope.match(/NSArray \*rows=W3Rows\(db,([\s\S]+?),@\[term/);
 assert.ok(query);
 const sqlText=[...query[1].matchAll(/"([^"]*)"/g)].map(x=>x[1]).join('');
 const cards=term=>db.prepare(sqlText).all(term);
 assert.equal(cards(word).length,203);
 assert.deepEqual(new Set(cards(word).filter(x=>x.text===sentence).map(x=>x.source_title)),new Set(['Book A','Book B',null]));
 assert.equal(cards(phrase)[0].id,phraseID);
 db.prepare('INSERT INTO wd3_favorite_events VALUES(?,?,?,1)').run('1'.repeat(32),first,100);
 assert.equal(cards(word)[0].id,first); assert.equal(cards(word)[0].favorite,1);
 assert.equal(cards(word).find(x=>x.id===absent).source_title,null);
 // An actual source UI query should never leak legacy raw context or a title guess.
 assert.ok(readSQL.some(x=>x.includes('SELECT book_id,chapter_index,char_offset FROM wd3_sentence_locations')));
 db.close();
});

test('synthetic corpus deletion/collection/locations persist on reopen; UI uses live cards and exact local identity', t=>{
 const folder=mkdtempSync(join(tmpdir(),'wd-corpus15-'));t.after(()=>rmSync(folder,{recursive:true,force:true}));
 const path=join(folder,'state.sqlite');let db=new DatabaseSync(path);legacy(db);db.exec(sql(src,'WDL3Schema'));
 const term=hash(['wd3/term','phrase','take off']);
 const sentence='We take off now.';const id=hash(['wd3/sentence',term,sentence,'1','Same title']);
 const a=hash(['synthetic-edition-A']), b=hash(['synthetic-edition-B']);
 db.prepare('INSERT INTO wd3_terms VALUES(?,?,?)').run(term,'phrase','take off');
 db.prepare('INSERT INTO wd3_sentences VALUES(?,?,?,?,?)').run(id,term,sentence,'Same title',10);
 db.prepare('INSERT INTO wd3_sentence_locations VALUES(?,?,?,?)').run(id,a,0,3);
 db.prepare('INSERT INTO wd3_favorite_events VALUES(?,?,?,1)').run('2'.repeat(32),id,11);
 db.close(); db=new DatabaseSync(path);
 // Host-side invariant model only: unlike a real UIKit test, this uses
 // synthetic chapter records and exact deterministic strings.
 const card=db.prepare('SELECT * FROM wd3_sentences').get();
 const loc=db.prepare('SELECT * FROM wd3_sentence_locations').get();
 const editionA={bookID:a,title:'Same title',chapters:[sentence]};
 const editionB={bookID:b,title:'Same title',chapters:[sentence]};
 const canJump=(book,location,card)=>{
   if(!book||book.bookID!==location.book_id)return false;
   const text=book.chapters[location.chapter_index], at=location.char_offset;
   return !!text && at>=0 && at<text.length && text===card.text && text.slice(at).startsWith('take off');
 };
 assert.ok(canJump(editionA,loc,card));assert.ok(!canJump(editionB,loc,card));
 assert.ok(!canJump(null,loc,card));assert.ok(!canJump({...editionA,chapters:['We take on now.']},loc,card));
 assert.ok(!canJump(editionA,{...loc,char_offset:4},card));
 assert.equal(db.prepare('SELECT favorite FROM wd3_favorite_events WHERE sentence_id=?').get(id).favorite,1);
 // Book deletion does not affect example or favorite.
 db.exec('DELETE FROM book_meta');
 assert.equal(db.prepare('SELECT COUNT(*) n FROM wd3_sentences').get().n,1);
 db.exec('BEGIN IMMEDIATE');
 db.prepare('INSERT INTO wd3_sentence_deletions VALUES(?)').run(id);
 db.prepare('DELETE FROM wd3_favorite_events WHERE sentence_id=?').run(id);
 db.prepare('DELETE FROM wd3_sentence_locations WHERE sentence_id=?').run(id);
 db.prepare('DELETE FROM wd3_sentences WHERE id=?').run(id);
 db.exec('COMMIT');db.close();db=new DatabaseSync(path);
 assert.equal(db.prepare('SELECT COUNT(*) n FROM wd3_sentences').get().n,0);
 assert.equal(db.prepare('SELECT COUNT(*) n FROM wd3_favorite_events').get().n,0);
 assert.equal(db.prepare('SELECT COUNT(*) n FROM wd3_sentence_locations').get().n,0);
 assert.equal(db.prepare('SELECT COUNT(*) n FROM wd3_sentence_deletions').get().n,1);
 assert.equal(db.prepare('SELECT COUNT(*) n FROM wd3_terms').get().n,1);
 db.close();
 const ui=readFileSync(new URL('../Sources/WDVocabViewController.m',import.meta.url),'utf8');
 const speech=readFileSync(new URL('../Sources/WDOfflineSpeech.m',import.meta.url),'utf8');
 // Static integration pins, not claims of executing UIKit/AVSpeechSynthesizer.
 assert.ok(ui.includes('learningSentencesForWord')&&ui.includes('setLearningSentenceID')&&ui.includes('deleteLearningSentenceID'));
 assert.ok(ui.includes('removeObjectForKey:@"context_sentence"'));
 assert.ok(ui.includes('[book.bookID isEqualToString:bookID]')&&ui.includes('rangeOfComposedCharacterSequenceAtIndex:anchor')&&ui.includes('[actual precomposedStringWithCanonicalMapping]'));
 assert.ok(ui.includes('cell.jump.hidden = self.busy || ![self.verified[identifier]'));
 assert.ok(ui.includes('WDCorpusBook(location,card,self.word,url)')); // revalidation at tap
 assert.ok(ui.includes('[cell.speech setWord:self.word sentence:cell.text.text]'));
 assert.ok(speech.includes('语音不可用')&&speech.includes('UIAccessibilityAnnouncementNotification'));
});
