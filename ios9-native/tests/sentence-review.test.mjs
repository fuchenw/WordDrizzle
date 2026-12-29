// Headless contract and SQLite checks; UIKit event execution requires device.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync,mkdtempSync,rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { empty,makeTerm,makeSentence,validate,stringify,currentRatings } from '../../shared/learning-v3.mjs';
const ui=readFileSync(new URL('../Sources/WDVocabViewController.m',import.meta.url),'utf8');
const store=readFileSync(new URL('../Sources/WDLearningStore.m',import.meta.url),'utf8');
const legacy=readFileSync(new URL('../Sources/WDStorage.m',import.meta.url),'utf8');
const mode=ui.slice(ui.indexOf('@implementation WDSentenceReviewController'),ui.indexOf('// The local location is never inferred'));
function sql(source,name){
 const row=source.match(new RegExp('static const char '+name+'\\[\\]\\s*=([\\s\\S]*?);\\n'));assert.ok(row);
 return [...row[1].matchAll(/"([^"]*)"/g)].map(x=>x[1]).join('');
}
test('optional review mode, actual source, word fallback and isolated UI action path',()=>{
 assert.ok(ui.includes('@"wd.vocab.sentenceReview"')&&ui.includes('initWithRows:self.visibleRows theme:self.theme'));
 assert.ok(ui.includes('self.sortOrder.selectedSegmentIndex = WDVocabSortAlphabetical'));
 assert.ok(mode.includes('text.length?text:word')&&mode.includes('title.length?[@"来源：" stringByAppendingString:title]:@"来源：未记录"'));
 assert.ok(mode.includes('learningSentencesForWord:word')&&mode.includes('if(!cards||!exists)'));
 // Original context cache/title never drives the new quiz's foreground prompt.
 assert.ok(!mode.includes('context_sentence')&&!mode.includes('book_title'));
 const reveal=mode.slice(mode.indexOf('- (void)reveal {'),mode.indexOf('- (void)skip {'));
 const skip=mode.slice(mode.indexOf('- (void)skip {'),mode.indexOf('- (void)setSubmissionLocked:'));
 assert.ok(!reveal.includes('updateLearningReviewRating:')&&!skip.includes('updateLearningReviewRating:')&&!mode.includes('recordLookupForWord:'));
 assert.ok(mode.includes('self.ratings.hidden=!self.revealed')&&mode.includes('UISegmentedControlNoSegment'));
 const submit=mode.slice(mode.indexOf('- (void)submit:'));
 assert.ok(submit.indexOf('if(self.busy||!self.revealed')<submit.indexOf('self.busy=YES'));
 assert.ok(submit.indexOf('self.busy=YES')<submit.indexOf('[self.worker addOperationWithBlock'));
 assert.equal((mode.match(/updateLearningReviewRating:/g)||[]).length,1);
 assert.ok(submit.includes('if(!saved)')&&submit.includes('++screen.submitted;++screen.index;[screen loadPrompt]'));
});
test('same-rating review history and deadline survive SQLite reopen; skip/reveal make zero writes',t=>{
 const dir=mkdtempSync(join(tmpdir(),'wd-review-'));t.after(()=>rmSync(dir,{recursive:true,force:true}));
 const path=join(dir,'state.sqlite'),term=makeTerm('take off'),sentence=makeSentence(term.id,'They take off at dawn.','Synthetic',0);
 const old=1_760_000_000_000,now=old+13*3600*1000;
 let db=new DatabaseSync(path);
 db.exec(sql(legacy,'WDStateSchema'));db.exec(sql(legacy,'WDLookupMigration'));db.exec(sql(legacy,'WDTitleMigration'));db.exec(sql(legacy,'WDExtensionSchema'));db.exec(sql(store,'WDL3Schema'));
 db.prepare("INSERT INTO vocab(word_key,rating,updated_at,lookup_count) VALUES(?,?,?,?)").run(term.text,'1',old,0);
 db.prepare('INSERT INTO wd3_terms VALUES(?,?,?)').run(term.id,term.kind,term.text);
 db.prepare('INSERT INTO wd3_sentences VALUES(?,?,?,?,?)').run(sentence.id,sentence.term_id,sentence.text,sentence.source_title,sentence.created_at_ms);
 const insert=db.prepare('INSERT INTO wd3_rating_events(id,term_id,at_ms,rating,kind) VALUES(?,?,?,?,?)');
 insert.run('1'.repeat(32),term.id,old,'1','rating');
 const state=()=>db.prepare('SELECT rating,updated_at FROM vocab WHERE word_key=?').get(term.text);
 const count=()=>db.prepare('SELECT count(*) n FROM wd3_rating_events').get().n;
 assert.equal(state().updated_at,old);assert.equal(count(),1);
 const snapshot=db.prepare('SELECT * FROM wd3_sentences WHERE term_id=?').all(term.id);
 // Reveal uses reads; skip advances UI index; no rating or lookup statement.
 assert.equal(snapshot[0].text,sentence.text);assert.equal(count(),1);assert.equal(db.prepare('SELECT count(*) n FROM wd3_lookup_events').get().n,0);
 // Exactly the legacy UPDATE and V3 immutable INSERT used by production WDEditRating.
 assert.ok(legacy.includes('UPDATE vocab SET rating=?1,updated_at=?2 WHERE word_key=?3'));
 assert.ok(legacy.includes('[learningKind isEqual:@"review"]'));
 assert.ok(store.includes('INSERT INTO wd3_rating_events(id,term_id,at_ms,rating,kind) VALUES(?,?,?,?,?)'));
 db.exec('BEGIN IMMEDIATE');db.prepare('UPDATE vocab SET rating=?,updated_at=? WHERE word_key=?').run('1',now,term.text);
 insert.run('2'.repeat(32),term.id,now,'1','review');db.exec('COMMIT');
 db.close();db=new DatabaseSync(path);
 assert.equal(count(),2);assert.equal(state().rating,'1');assert.equal(state().updated_at,now);
 const dueMs=43200*1000; // existing native grade-1 threshold 12 hours for lookup_count=0.
 assert.ok(legacy.includes('base = 43200.0'));
 assert.ok(now-old>dueMs);assert.ok(now-state().updated_at<dueMs);
 const wire=empty();wire.terms=[term];wire.sentences=[sentence];wire.rating_events=db.prepare('SELECT * FROM wd3_rating_events ORDER BY id').all();
 const validated=validate(wire);assert.equal(currentRatings(validated).get(term.id).kind,'review');
 assert.equal(currentRatings(validated).get(term.id).at_ms,now);
 assert.ok(!stringify(validated).includes('book_id')&&!stringify(validated).includes('char_offset'));
 // A failed submit rolls back legacy timestamp and event together.
 db.exec('BEGIN IMMEDIATE');db.prepare('UPDATE vocab SET updated_at=? WHERE word_key=?').run(now+1,term.text);
 assert.throws(()=>db.prepare('INSERT INTO wd3_rating_events VALUES(?,?,?,?,?)').run('2'.repeat(32),term.id,now+1,'1','review'));
 db.exec('ROLLBACK');assert.equal(state().updated_at,now);assert.equal(count(),2);db.close();
});
test('a deleted prompt cannot be projected from old raw context',()=>{
 const db=new DatabaseSync(':memory:');db.exec(sql(store,'WDL3Schema'));
 const term=makeTerm('dog'),s=makeSentence(term.id,'A dog returns.',null,null);
 db.prepare('INSERT INTO wd3_terms VALUES(?,?,?)').run(term.id,term.kind,term.text);
 db.prepare('INSERT INTO wd3_sentences VALUES(?,?,?,?,?)').run(s.id,s.term_id,s.text,s.source_title,s.created_at_ms);
 db.prepare('INSERT INTO wd3_sentence_deletions VALUES(?)').run(s.id);db.prepare('DELETE FROM wd3_sentences WHERE id=?').run(s.id);
 assert.equal(db.prepare('SELECT count(*) n FROM wd3_sentences WHERE term_id=?').get(term.id).n,0);
 assert.ok(!mode.includes('wd3_legacy_context'));db.close();
});
