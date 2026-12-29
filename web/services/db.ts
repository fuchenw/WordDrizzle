import type { VocabEventRow, ReadingSessionRow } from './nativeSync';
export type Bookmark = {
  id?: number;
  bookId: number;
  cfi: string;
  title: string;
  note: string;
  createdAt: number;
};
import Dexie, { Table, type Transaction } from 'dexie';
import { captureMigrationBackup, migrateLearning, inferRating, oldTables, localLearningTables } from './learningMigration';
import { compareLearningEvents, learningTables, makeSentence, makeTerm, newEventId, isRating, normalizeTerm, knownTime, knownCount, type Term, type Sentence, type RatingEvent, type LookupBaseline, type LookupEvent, type ReadingEvent, type FavoriteEvent, type SentenceDeletion, type SentenceLocation, type LearningRows } from './learning';
import { SETTINGS_ID, normalizeSettings } from './settings';
import {
  Annotation,
  Book,
  KnownWordStatus,
  KnownWordsMap,
  UserSettingsRecord,
  VocabWord,
  WordLevel,
  WordStatus
} from '../types';
import { normalizeWordKey, type VocabRow } from './nativeSync';

export class WordDrizzleDB extends Dexie {
  terms!: Table<Term,string>;
  sentences!: Table<Sentence,string>;
  rating_events!: Table<RatingEvent,string>;
  lookup_baselines!: Table<LookupBaseline,string>;
  lookup_events!: Table<LookupEvent,string>;
  reading_events!: Table<ReadingEvent,string>;
  favorite_events!: Table<FavoriteEvent,string>;
  sentence_deletions!: Table<SentenceDeletion,string>;
  sentenceLocations!: Table<SentenceLocation, [string,number,string]>;
  migrationBackup!: Table<{table:string;key:any;row:any},number>;
  legacyAmbiguities!: Table<{table:string;key:string;reason:string;value:unknown},number>;
  books!: Table<Book,number>;
  vocab!: Table<VocabWord>;
  settings!: Table<UserSettingsRecord>;
  annotations!: Table<Annotation>;

  vocabEvents!: Table<VocabEventRow, number>;
  readingSessions!: Table<ReadingSessionRow, number>;
  bookmarks!: Table<Bookmark, number>;
  pending!: Table<{ word: string; count: number }, string>;
  ratings!: Table<{ word: string; rating: KnownWordStatus; stamp: number }, string>;
  constructor(name='OpenDialectDB', migrationHook?: (tx: Transaction)=>Promise<void>) {
    // Keep existing libraries accessible after the rename.
    super(name);
    // Version 2: Ensure clean schema initialization
    this.version(2).stores({
      books: '++id, &hash, title, lastCfi, addedDate',
      vocab: '++id, &word, level, status, addedDate, [status+level]'
    });
    this.version(3).stores({
      books: '++id, &hash, title, lastCfi, addedDate',
      vocab: '++id, &word, level, status, addedDate, bookId, [status+level], [bookId+status]',
      settings: 'id',
      annotations: '++id, bookId, cfiRange, type, addedDate, [bookId+type]'
    });
    this.version(4)
      .stores({
        vocab:
          '++id, &word, level, status, addedDate, bookId, [status+level], [bookId+status], rating, updatedAt, lookupCount',
        vocabEvents: '++id,word_key,created_at',
        readingSessions: '++id,date_key',
        bookmarks: '++id,bookId,&[bookId+cfi]',
        pending: 'word',
        ratings: 'word'
      })
      .upgrade(async (tx) => {
        const settings = normalizeSettings(await tx.table('settings').get(SETTINGS_ID));
        const titles = new Map<number, string>();
        await tx.table('books').each((b: Book) => {
          titles.set(b.id, b.title);
        });
        await tx
          .table('vocab')
          .toCollection()
          .modify((w: VocabWord) => {
            w.rating = Object.hasOwn(settings.knownWords, w.word)
              ? settings.knownWords[w.word]
              : w.status === WordStatus.Ignored
                ? 'i'
                : w.status === WordStatus.Known
                  ? Number(w.level) === 5
                    ? '5'
                    : 'w'
                  : inferRating(w) ?? undefined;
            w.bookTitle = titles.get(w.bookId);
            w.lookupCount = 0;
            w.updatedAt = knownTime(w.addedDate) ?? undefined;
          });
      });
    this.version(5).stores({
      terms: 'id,&text,kind', sentences: 'id,term_id', rating_events: 'id,term_id',
      lookup_baselines: 'term_id', lookup_events: 'id,term_id', reading_events: 'id,day',
      favorite_events: 'id,sentence_id', sentence_deletions: 'sentence_id',
      sentenceLocations: '[sentence_id+bookId+cfi],sentence_id,bookId',
      migrationBackup: '++id,table', legacyAmbiguities: '++id,table'
    }).upgrade(async tx => {
      await captureMigrationBackup(tx);
      await migrateLearning(tx);
      if(migrationHook) await migrationHook(tx); // test-only failure injection
    });
  }
}

export const db = new WordDrizzleDB();

// Per-key changes are folded into the settings snapshot on bulk replacement.
export const getUserSettings = async () => {
  const current = normalizeSettings(await db.settings.get(SETTINGS_ID));
  const changes = await db.ratings.toArray();
  for (const { word, rating, stamp } of changes) {
    Object.defineProperty(current.knownWords, word, {
      value: rating,
      enumerable: true,
      configurable: true,
      writable: true
    });
    current.knownWordsUpdatedAt = Math.max(current.knownWordsUpdatedAt, stamp);
  }
  return current;
};

type SettingsPatch = Partial<UserSettingsRecord>;
export const updateUserSettings = (patch: SettingsPatch | ((current: UserSettingsRecord) => SettingsPatch)) =>
  db.transaction('rw', [db.settings, db.ratings, db.terms, db.rating_events], async () => {
    const current = await getUserSettings();
    const updates = typeof patch === 'function' ? patch(current) : patch;
    const next = normalizeSettings({ ...current, ...updates });
    if ('knownWords' in updates && updates.knownWordsUpdatedAt === undefined) {
      next.knownWordsUpdatedAt = Math.max(Date.now(), current.knownWordsUpdatedAt + 1);
    }
    if('knownWords' in updates)for(const [word,rating] of Object.entries(next.knownWords)) {
      if(isRating(rating)&&current.knownWords[word]!==rating) {
        const term=await ensureTerm(word);
        await db.rating_events.add({id:newEventId(),term_id:term.id,at_ms:Date.now(),rating,kind:'rating'});
      }
    }
    await db.settings.put(next);
    await db.ratings.clear();
    return next;
  });

export const setWordStatus = (word: string, status: KnownWordStatus) => syncWordVocabStatus(word,status);

export const addBookToLibrary = async (
  file: File,
  hash: string,
  title: string,
  author: string,
  coverUrl: string
) => {
  const buffer = await file.arrayBuffer();
  await db.books.add({
    hash,
    title,
    author: author || 'Unknown',
    coverUrl: coverUrl || '',
    data: buffer,
    lastCfi: '',
    addedDate: Date.now()
  });
};

export const updateBookProgress = async (id: number, cfi: string) => {
  await db.books.update(id, { lastCfi: cfi });
};

export const markWordAsKnown = (word:string)=>syncWordVocabStatus(word,'w');
// Learning terms have no destructive bulk removal. Legacy helper removes
// only its local display row; immutable history is retained.
export const removeKnownWord=async(word:string)=>{
  const old=await db.vocab.get({word});if(old?.id&&old.status===WordStatus.Known)await db.vocab.delete(old.id);
};
export const addWordToLearning=(word:string,level:number,translation:string,context:string,bookId:number)=>
  syncWordVocabStatus(word,isRating(String(level))?String(level) as KnownWordStatus:'1',{translation,context,bookId});

export function mergeContextSentences(existing = '', incoming = '', maxCount = 3, maxLength = 600) {
  const unique = new Map<string, string>();
  for (const sentence of [incoming, existing].flatMap((s) => s.split(' | '))) {
    const clean = sentence.trim().replace(/\s+/g, ' ');
    if (clean && !unique.has(clean.toLowerCase())) unique.set(clean.toLowerCase(), clean);
  }
  return [...unique.values()]
    .slice(0, maxCount)
    .join(' | ')
    .slice(0, maxLength)
    .replace(/[\uD800-\uDBFF]$/, '');
}

export type LearningContext = { translation?: string; context?: string; bookId?: number; bookTitle?: string; cfi?: string };
const contextTables=[db.terms,db.sentences,db.sentence_deletions,db.sentenceLocations,db.books,db.legacyAmbiguities];
const metaValid=(s:unknown)=>typeof s==='string'&&!!s.trim();
async function ensureTerm(raw:string) {
  const term=makeTerm(raw);
  await db.terms.put(term);
  return term;
}
async function saveSentenceInTransaction(term:Term, context:LearningContext, time:number|null) {
  if(!context.context?.trim())return null;
  const book=context.bookId===undefined?undefined:await db.books.get(context.bookId);
  let sentence:Sentence;
  try{sentence=makeSentence(term.id,context.context,context.bookTitle??book?.title??null,time);}
  catch {await db.legacyAmbiguities.add({table:'sentences',key:term.id,reason:'unrepresentable local context',value:context.context});return null;}
  if(await db.sentence_deletions.get(sentence.id)) return null;
  const old=await db.sentences.get(sentence.id);
  if(old) sentence.created_at_ms=old.created_at_ms===null?time:time===null?old.created_at_ms:Math.min(old.created_at_ms,time);
  await db.sentences.put(sentence);
  if(book?.hash && book.id!==undefined && context.cfi) await db.sentenceLocations.put({
    sentence_id:sentence.id,bookId:book.id,bookHash:book.hash,cfi:context.cfi
  });
  return sentence;
}
export const saveLearningSentence=(raw:string,context:LearningContext,at_ms=Date.now())=>
  db.transaction('rw',contextTables,async()=>{
    if(!metaValid(context.context))throw new Error('Sentence not available');
    const term=await ensureTerm(raw);
    const row=await saveSentenceInTransaction(term,context,at_ms);
    if(!row)throw new Error('Sentence empty or already deleted');
    return row;
  });
export const setLearningFavorite=(sentence_id:string,favorite:boolean)=>
  db.transaction('rw',[db.sentences,db.sentence_deletions,db.favorite_events],async()=>{
    if(!await db.sentences.get(sentence_id)||await db.sentence_deletions.get(sentence_id))throw new Error('Sentence not available');
    const row={id:newEventId(),sentence_id,at_ms:Date.now(),favorite};
    await db.favorite_events.add(row);return row;
  });
export const deleteLearningSentence=(sentence_id:string)=>
  db.transaction('rw',[db.sentences,db.sentence_deletions,db.favorite_events,db.sentenceLocations],async()=>{
    if(!await db.sentences.get(sentence_id)&&!await db.sentence_deletions.get(sentence_id))throw new Error('Sentence not available');
    await db.sentence_deletions.put({sentence_id});
    await db.sentences.delete(sentence_id);
    await db.favorite_events.where('sentence_id').equals(sentence_id).delete();
    await db.sentenceLocations.where('sentence_id').equals(sentence_id).delete();
  });
export const recordLookup = (raw: string, meta?:LearningContext) =>
  db.transaction('rw', [db.vocab, db.pending,db.lookup_baselines,db.lookup_events,...contextTables], async () => {
    const term=await ensureTerm(raw);
    const current=(await db.lookup_baselines.get(term.id))?.count??0;
    const oldCount=(await db.lookup_events.where('term_id').equals(term.id).toArray()).reduce((n,r)=>n+r.count,current);
    if(!Number.isSafeInteger(oldCount+1))throw new Error('Learning lookup total exceeds safe integer');
    await db.lookup_events.add({id:newEventId(),term_id:term.id,at_ms:Date.now(),count:1});
    if(meta) await saveSentenceInTransaction(term,meta,Date.now());
    const word=term.text;
    const w = await db.vocab.get({ word });
    if (w) await db.vocab.update(w.id, { lookupCount: (w.lookupCount ?? 0) + 1 });
    else await db.pending.put({ word, count: ((await db.pending.get(word))?.count ?? 0) + 1 });
  });
export const recordLearningLookup=recordLookup;
export const readLearningRows=()=>db.transaction('r',learningTables.map(n=>db.table(n)),async()=>{
  const result={format_version:3} as LearningRows;
  for(const name of learningTables) (result[name] as any)=await db.table(name).toArray();
  return result;
});
export const recordLearningReading=(row:Omit<ReadingEvent,'id'>,legacy?:Omit<ReadingSessionRow,'id'>)=>
  db.transaction('rw',[db.reading_events,db.readingSessions],async()=>{
    if(knownTime(row.at_ms)===null || row.day===null || row.utc_offset_min===null ||
       !Number.isInteger(row.utc_offset_min)||Math.abs(row.utc_offset_min)>840 ||
       knownCount(row.duration_ms)===null||row.duration_ms>86400000||knownCount(row.chars_read)===null||
       (!row.duration_ms&&!row.chars_read))throw new Error('Invalid reading activity');
    const shifted=row.at_ms+row.utc_offset_min*60000, end=shifted+Math.max(row.duration_ms-1,0);
    if(shifted<0||end>253402300799999||Math.floor(shifted/86400000)!==Math.floor(end/86400000)||
      new Date(shifted).toISOString().slice(0,10)!==row.day)throw new Error('Unsplit or inconsistent reading interval');
    const prior=await db.reading_events.where('day').equals(row.day).toArray();
    if(!Number.isSafeInteger(prior.reduce((n,r)=>n+r.duration_ms,row.duration_ms))||
       !Number.isSafeInteger(prior.reduce((n,r)=>n+r.chars_read,row.chars_read)))throw new Error('Daily reading total exceeds safe integer');
    const event={id:newEventId(),...row};await db.reading_events.add(event);
    if(legacy) await db.readingSessions.add(legacy as ReadingSessionRow);
    return event;
  });
export const syncWordVocabStatus = async (
  raw: string,
  rating: KnownWordStatus,
  meta?: LearningContext, kind: 'rating'|'review'='rating'
) => {
  const word = normalizeTerm(raw);
  return db.transaction(
    'rw',
    [db.vocab, db.ratings, db.vocabEvents, db.pending, db.annotations, db.rating_events,...contextTables],
    async () => {
      const old = await db.vocab.get({ word });
      const at_ms=Date.now();
      const stamp = Math.max(at_ms, (old?.updatedAt ?? 0) + 1);
      const term=await ensureTerm(raw);
      await db.rating_events.add({id:newEventId(),term_id:term.id,at_ms,rating,kind});
      if(meta)await saveSentenceInTransaction(term,meta,at_ms);
      const next: VocabWord = {
        ...old,
        word,
        rating,
        status: ratingToWordStatus(rating),
        level: ratingToWordLevel(rating),
        updatedAt: stamp,
        addedDate: old?.addedDate ?? stamp,
        lookupCount: old?.lookupCount ?? (await db.pending.get(word))?.count ?? 0,
        bookTitle: meta?.bookTitle || old?.bookTitle,
        bookId: meta?.bookId ?? old?.bookId,
        translation: meta?.translation || old?.translation,
        contextSentence: mergeContextSentences(old?.contextSentence, meta?.context)
      };
      if (meta?.bookId) {
        next.sourceHash = undefined;
        next.chapterIndex = undefined;
        next.charOffset = undefined;
      }
      await db.vocab.put(next);
      await db.pending.delete(word);
      await db.ratings.put({ word, rating, stamp });
      if (meta?.cfi && meta.bookId) await addAnnotation(meta.bookId, meta.cfi, raw, rating);
      if (old?.rating !== rating)
        await db.vocabEvents.add({
          word_key: word,
          old_rating: old?.rating ?? null,
          new_rating: rating,
          book_id: next.sourceHash ?? null,
          created_at: stamp
        } as VocabEventRow);
      return stamp;
    }
  );
};

export const recordLearningRating=syncWordVocabStatus;

const ratingToWordStatus = (rating: KnownWordStatus): WordStatus => {
  if (rating === '1' || rating === '2' || rating === '3' || rating === '4') {
    return WordStatus.Learning;
  }
  return rating === 'i' ? WordStatus.Ignored : WordStatus.Known;
};

const ratingToWordLevel = (rating: KnownWordStatus): WordLevel => {
  if (rating === '1' || rating === '2' || rating === '3' || rating === '4' || rating === '5') {
    return Number(rating) as WordLevel;
  }
  return WordLevel.Foundational;
};

export const applyNativeSyncVocab = async (
  rows: VocabRow[],
  events: VocabEventRow[] = [],
  sessions: ReadingSessionRow[] = []
) => {
  await db.transaction(
    'rw',
    [db.settings, db.ratings, db.vocab, db.books, db.vocabEvents, db.readingSessions],
    async () => {
      await db.vocabEvents.bulkPut(events);
      await db.readingSessions.bulkPut(sessions);
      const currentSettings = await getUserSettings();
      const books = await db.books.toArray();
      const hashToBookId = new Map<string, number>();
      for (const book of books) {
        if (typeof book.id === 'number' && book.hash) {
          hashToBookId.set(book.hash, book.id);
        }
      }

      const nextKnownWords: KnownWordsMap = Object.create(null);
      const normalizedToExistingKeys = new Map<string, string[]>();
      for (const [key, value] of Object.entries(currentSettings.knownWords)) {
        nextKnownWords[key] = value;
        const normalized = normalizeWordKey(key);
        if (!normalized) continue;
        const list = normalizedToExistingKeys.get(normalized);
        if (list) list.push(key);
        else normalizedToExistingKeys.set(normalized, [key]);
      }

      const titles = new Map(books.map((b) => [b.id, b.title]));
      const existingVocab = await db.vocab.toArray();
      const vocabByExactWord = new Map<string, VocabWord>();
      const vocabByNormalized = new Map<string, VocabWord>();
      for (const item of existingVocab) {
        vocabByExactWord.set(item.word, item);
        const normalized = normalizeWordKey(item.word);
        if (normalized && !vocabByNormalized.has(normalized)) {
          vocabByNormalized.set(normalized, item);
        }
      }

      for (const row of rows) {
        const existingKeys = normalizedToExistingKeys.get(row.word_key);
        if (existingKeys && existingKeys.length > 0) {
          for (const existingKey of existingKeys) {
            nextKnownWords[existingKey] = row.rating;
          }
        } else {
          nextKnownWords[row.word_key] = row.rating;
        }

        const nextStatus = ratingToWordStatus(row.rating);
        const nextLevel = ratingToWordLevel(row.rating);
        const mappedBookId = row.book_id ? hashToBookId.get(row.book_id) : undefined;
        const existing = vocabByExactWord.get(row.word_key) ?? vocabByNormalized.get(row.word_key);
        const details = {
          rating: row.rating,
          lookupCount: row.lookup_count ?? 0,
          updatedAt: row.updated_at,
          bookTitle: row.book_title ?? existing?.bookTitle ?? titles.get(mappedBookId),
          sourceHash: row.book_id ?? undefined,
          chapterIndex: row.chapter_index ?? undefined,
          charOffset: row.char_offset ?? undefined
        };
        if (existing?.id) {
          const nextContext = row.context_sentence !== null ? row.context_sentence : existing.contextSentence;
          const nextBookId = mappedBookId !== undefined ? mappedBookId : existing.bookId;
          const nextAddedDate = row.updated_at > 0 ? row.updated_at : existing.addedDate;
          await db.vocab.update(existing.id, {
            ...details,
            status: nextStatus,
            level: nextLevel,
            contextSentence: nextContext,
            bookId: nextBookId,
            addedDate: nextAddedDate
          });
        } else {
          const added: VocabWord = {
            word: row.word_key,
            level: nextLevel,
            ...details,
            status: nextStatus,
            contextSentence: row.context_sentence ?? undefined,
            bookId: mappedBookId,
            addedDate: row.updated_at > 0 ? row.updated_at : Date.now()
          };
          const id = await db.vocab.add(added);
          added.id = typeof id === 'number' ? id : undefined;
          vocabByExactWord.set(added.word, added);
          vocabByNormalized.set(row.word_key, added);
        }
      }

      const plainKnownWords: KnownWordsMap = {};
      for (const key of Object.keys(nextKnownWords)) {
        Object.defineProperty(plainKnownWords, key, {
          value: nextKnownWords[key],
          enumerable: true,
          writable: true,
          configurable: true
        });
      }

      const nextSettings = normalizeSettings({
        ...currentSettings,
        knownWords: plainKnownWords,
        knownWordsUpdatedAt: Math.max(Date.now(), currentSettings.knownWordsUpdatedAt + 1)
      });
      await db.settings.put(nextSettings);
      await db.ratings.clear();
    }
  );
};

export const getKnownWordsSet = async (): Promise<Set<string>> => {
  const words = await db.vocab.where('status').equals(WordStatus.Known).toArray();
  return new Set(words.map((w) => w.word));
};

export const getLearningWordsByBook = async (bookId: number) => {
  return db.vocab.where('[bookId+status]').equals([bookId, WordStatus.Learning]).toArray();
};

export const addAnnotation = async (
  bookId: number,
  cfiRange: string,
  text: string,
  status?: KnownWordStatus
) => {
  const existing = await db.annotations
    .where('bookId')
    .equals(bookId)
    .and((annotation) => annotation.cfiRange === cfiRange)
    .first();
  if (existing?.id) {
    await db.annotations.update(existing.id, {
      text,
      status,
      addedDate: Date.now()
    });
    return existing.id;
  }
  return db.annotations.add({
    bookId,
    cfiRange,
    text,
    status,
    type: 'phrase',
    addedDate: Date.now()
  });
};

// Full local migration snapshot, not an exchange file. Old tables remain in
// place after upgrading. An explicit restore should only be used before any
// new activity; do not clear or overwrite later reader records implicitly.
export const readMigrationBackup=()=>db.migrationBackup.toArray();
export async function restoreMigrationBackup(target:WordDrizzleDB, source=db) {
  if(target.name===source.name)throw new Error('Restore into a separate empty database only');
  const saved=await source.migrationBackup.toArray();
  if(!saved.length)throw new Error('No stored migration backup');
  await target.transaction('rw', [...oldTables,...learningTables,...localLearningTables].map(n=>target.table(n)),async(tx)=>{
    for(const name of [...oldTables,...learningTables,...localLearningTables])
      if(await tx.table(name).count())throw new Error('Recovery database must be empty');
    for(const name of oldTables) {
      for(const row of saved.filter(r=>r.table===name)) await tx.table(name).add(row.row);
    }
    await captureMigrationBackup(tx);
    await migrateLearning(tx);
  });
}
export function projectLearningVocab(rows:LearningRows,old:VocabWord[]) {
  const byTerm=new Map<string,VocabWord>();
  for(const w of old) {try {byTerm.set(makeTerm(w.word).id,w);}catch{/* unrepresentable legacy row remains stored */}}
  const ratings=new Map<string,RatingEvent>();
  for(const event of rows.rating_events) {
    const prior=ratings.get(event.term_id);
    if(!prior||compareLearningEvents(prior,event)<0)ratings.set(event.term_id,event);
  }
  const counts=new Map(rows.lookup_baselines.map(r=>[r.term_id,r.count]));
  for(const event of rows.lookup_events)counts.set(event.term_id,(counts.get(event.term_id)??0)+event.count);
  const sentences=new Map<string,Sentence[]>();
  for(const row of rows.sentences) {const list=sentences.get(row.term_id)??[];list.push(row);sentences.set(row.term_id,list);}
  const projection=rows.terms.map(term=>{
    const prev=byTerm.get(term.id),winner=ratings.get(term.id),rating=winner?.rating;
    const list=sentences.get(term.id)??[];
    return {...prev,word:term.text,rating,status:rating?ratingToWordStatus(rating):WordStatus.Unknown,
      level:rating?ratingToWordLevel(rating):prev?.level??WordLevel.Rare,lookupCount:counts.get(term.id)??0,
      updatedAt:winner?.at_ms??undefined,addedDate:prev?.addedDate??0,
      contextSentence:list.map(s=>s.text).join(' | '),bookTitle:list[0]?.source_title??undefined,learningSentences:list} as VocabWord & {learningSentences:Sentence[]};
  });
  const canonical=new Set(rows.terms.map(t=>t.id));
  return [...projection,...old.filter(w=>{try{return !canonical.has(makeTerm(w.word).id);}catch{return true;}}).map(w=>({...w,learningSentences:[] as Sentence[]}))];
}
export const readLearningVocab=()=>db.transaction('r',[db.vocab, ...learningTables.map(n=>db.table(n))],async()=>
  projectLearningVocab(await readLearningRows(),await db.vocab.toArray()));

// 11 calls after replacing/merging the eight canonical stores, inside its
// existing transaction (must include vocab, settings and ratings). No network,
// no wire parsing, and local book/CFI/translation fields survive projection.
export async function refreshLearningCompatibility(tx:Transaction,rows:LearningRows) {
  const table=tx.table('vocab'),existing=await table.toArray() as VocabWord[];
  const projected=projectLearningVocab(rows,existing);
  const exactWords=new Map(existing.map(w=>[w.word,w]));
  const termIds=new Set(rows.terms.map(t=>t.id));
  const knownWords:KnownWordsMap=Object.create(null);
  for(const item of projected) {
    let id:string;try{id=makeTerm(item.word).id;}catch{continue;}
    if(!termIds.has(id))continue;
    const {learningSentences:_,...record}=item;
    if(isRating(record.rating))knownWords[record.word]=record.rating;
    const exact=exactWords.get(record.word);
    // Keep legacy duplicate raw-word originals, but prefer an existing exact
    // row to avoid the unique word index when canonicalizing an alias.
    if(exact?.id!==undefined)record.id=exact.id;
    await table.put(record);
  }
  const settings=normalizeSettings(await tx.table('settings').get(SETTINGS_ID));
  await tx.table('settings').put({...settings,knownWords});
  await tx.table('ratings').clear();
}
