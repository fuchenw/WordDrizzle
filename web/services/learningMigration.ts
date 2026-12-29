import type { Transaction } from 'dexie';
import type { VocabWord, Book } from '../types';
import { compareLearningEvents, isRating, knownCount, knownTime, legacyEventId, makeSentence, makeTerm,
  type RatingEvent, type ReadingEvent, type Term } from './learning';

export const oldTables = ['books','vocab','settings','annotations','vocabEvents','readingSessions','bookmarks','pending','ratings'] as const;
export const localLearningTables = ['sentenceLocations','legacyAmbiguities','migrationBackup'] as const;
export async function captureMigrationBackup(tx: Transaction) {
  // Use the same version-change transaction: quota/errors abort both schema and
  // all new records, leaving the original database openable by the old app.
  const backup=tx.table('migrationBackup');
  for (const name of oldTables) {
    let count=0;
    const writes:Promise<unknown>[]=[];
    await tx.table(name).each((row,cursor)=> {
      writes.push(backup.add({table:name,key:cursor.primaryKey,row}));
      count++;
    });
    await Promise.all(writes);
    if (await backup.where('table').equals(name).count()!==count) throw new Error('Incomplete local migration backup');
  }
}
export function inferRating(word: VocabWord) {
  if (isRating(word.rating)) return word.rating;
  if (word.status==='ignored') return 'i';
  if (word.status==='known') return Number(word.level)===5?'5':'w';
  return isRating(String(word.level)) ? String(word.level) as RatingEvent['rating'] : null;
}
export async function migrateLearning(tx: Transaction) {
  const table=(n:string)=>tx.table(n);
  const anomalies=table('legacyAmbiguities');
  const raw=async (tableName:string,key:unknown,reason:string,value:unknown)=>{
    await anomalies.add({table:tableName,key:String(key),reason,value});
  };
  const ensure=async (value:string,tableName:string,key:unknown):Promise<Term|null>=>{
    let term:Term; try {term=makeTerm(value);}catch {await raw(tableName,key,'invalid term',value);return null;}
    await table('terms').put(term);return term;
  };
  const titles=new Map<number,Book>((await table('books').toArray()).map((b:Book)=>[b.id,b]));
  const legacyVocab=await table('vocab').toArray() as VocabWord[];
  const current=new Map<string,{term:Term;rating:RatingEvent['rating'];at_ms:number|null;priority:number}>();
  const choose=(term:Term,rating:unknown,at_ms:number|null,priority:number)=>{
    if (!isRating(rating)) return;
    const old=current.get(term.id);
    if (!old || old.priority<priority || (old.priority===priority && (old.at_ms??-1)<(at_ms??-1)))
      current.set(term.id,{term,rating,at_ms,priority});
  };
  const baseline=async (term:Term,count:unknown)=>{
    const value=knownCount(count);
    if(value===null)return;
    const previous=await table('lookup_baselines').get(term.id);
    await table('lookup_baselines').put({term_id:term.id,count:Math.max(value,previous?.count??0)});
  };
  for(const w of legacyVocab) {
    const term=await ensure(w.word,'vocab',w.id); if(!term)continue;
    choose(term,inferRating(w),knownTime(w.updatedAt),0);
    await baseline(term,w.lookupCount);
    if(!w.contextSentence)continue;
    const text=w.contextSentence;
    // Old code joined with this literal delimiter. Preserve the original
    // unsplit text locally as evidence even when a clean split is possible.
    const parts=text.split(' | ');
    const split=parts.length>1 && parts.every(s=>s.trim());
    if(parts.length>1)await raw('vocab',w.id,'legacy joined context; per-sentence source unknown',text);
    const source=split?null:w.bookTitle||titles.get(w.bookId)?.title||null;
    for(const sentence of split?parts:[text]) {
      try {
        const row=makeSentence(term.id,sentence,source,null);
        await table('sentences').put(row);
      } catch {
        await raw('vocab',w.id,'unrepresentable sentence/source',{sentence,source});
        try {await table('sentences').put(makeSentence(term.id,sentence,null,null));}catch{/* exact source text remains in backup */}
      }
    }
  }
  const settings=await table('settings').get('default');
  for(const [word,rating] of Object.entries(settings?.knownWords??{})) {
    const term=await ensure(word,'settings',word);if(term) {
      // Aggregate settings timestamp is not a per-word change time.
      const prior=current.get(term.id);
      choose(term,rating,prior?.rating===rating?prior.at_ms:null,1);
    }
  }
  for(const row of await table('ratings').toArray()) {
    const term=await ensure(row.word,'ratings',row.word);if(term)choose(term,row.rating,knownTime(row.stamp),2);
  }
  for(const row of await table('pending').toArray()) {
    const term=await ensure(row.word,'pending',row.word);if(term)await baseline(term,row.count);
  }
  const ordinal=new Map<string,number>();
  const historyId=(name:'rating_events'|'reading_events',parts:string[])=>{
    const key=JSON.stringify([name,...parts]), n=ordinal.get(key)??0;
    ordinal.set(key,n+1);return legacyEventId(name,parts,n);
  };
  for(const row of await table('vocabEvents').toArray()) {
    const term=await ensure(row.word_key,'vocabEvents',row.id);
    if(!term||!isRating(row.new_rating)){await raw('vocabEvents',row.id,'unknown rating',row);continue;}
    const at_ms=knownTime(row.created_at),rating=row.new_rating,kind='rating';
    const id=historyId('rating_events',[term.id,String(at_ms),rating,kind]);
    await table('rating_events').add({id,term_id:term.id,at_ms,rating,kind});
  }
  for(const {term,rating,at_ms} of current.values()) {
    const past=(await table('rating_events').where('term_id').equals(term.id).toArray() as RatingEvent[]).sort(compareLearningEvents).at(-1);
    if(past?.rating===rating)continue;
    const kind='snapshot',id=historyId('rating_events',[term.id,String(at_ms),rating,kind]);
    if(past && compareLearningEvents(past,{id,at_ms,kind})>0) await raw('vocab',term.id,'current rating conflicts with later history',{rating,at_ms,past});
    await table('rating_events').add({id,term_id:term.id,at_ms,rating,kind});
  }
  for(const row of await table('readingSessions').toArray()) {
    const day=typeof row.date_key==='string' && /^\d{4}-\d\d-\d\d$/.test(row.date_key) && !row.date_key.startsWith('0000') &&
      Number.isFinite(Date.parse(row.date_key+'T00:00:00Z')) && new Date(row.date_key+'T00:00:00Z').toISOString().slice(0,10)===row.date_key?row.date_key:null;
    const duration_ms=knownCount(row.duration_sec*1000),chars_read=knownCount(row.chars_read);
    if(duration_ms===null||duration_ms>86400000||chars_read===null||(!duration_ms&&!chars_read)) {
      await raw('readingSessions',row.id,'unrepresentable reading history',row);continue;
    }
    const fields={at_ms:null,day,utc_offset_min:null,duration_ms,chars_read};
    const id=historyId('reading_events',Object.values(fields).map(String));
    await table('reading_events').add({id,...fields} satisfies ReadingEvent);
  }
}
