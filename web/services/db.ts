import type { VocabEventRow, ReadingSessionRow } from './nativeSync';
export type Bookmark = {
  id?: number;
  bookId: number;
  cfi: string;
  title: string;
  note: string;
  createdAt: number;
};
import Dexie, { Table } from 'dexie';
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

class WordDrizzleDB extends Dexie {
  books!: Table<Book>;
  vocab!: Table<VocabWord>;
  settings!: Table<UserSettingsRecord>;
  annotations!: Table<Annotation>;

  vocabEvents!: Table<VocabEventRow, number>;
  readingSessions!: Table<ReadingSessionRow, number>;
  bookmarks!: Table<Bookmark, number>;
  pending!: Table<{ word: string; count: number }, string>;
  ratings!: Table<{ word: string; rating: KnownWordStatus; stamp: number }, string>;
  constructor() {
    // Keep existing libraries accessible after the rename.
    super('OpenDialectDB');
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
                  : (String(w.level || 1) as KnownWordStatus);
            w.bookTitle = titles.get(w.bookId);
            w.lookupCount = 0;
            w.updatedAt = w.addedDate;
          });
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
  db.transaction('rw', db.settings, db.ratings, async () => {
    const current = await getUserSettings();
    const updates = typeof patch === 'function' ? patch(current) : patch;
    const next = normalizeSettings({ ...current, ...updates });
    if ('knownWords' in updates && updates.knownWordsUpdatedAt === undefined) {
      next.knownWordsUpdatedAt = Math.max(Date.now(), current.knownWordsUpdatedAt + 1);
    }
    await db.settings.put(next);
    await db.ratings.clear();
    return next;
  });

export const setWordStatus = (word: string, status: KnownWordStatus) =>
  db.ratings.put({ word, rating: status, stamp: Date.now() });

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

export const markWordAsKnown = async (word: string) => {
  const existing = await db.vocab.where('word').equals(word).first();
  if (existing) {
    if (existing.id) await db.vocab.update(existing.id, { status: WordStatus.Known });
  } else {
    await db.vocab.add({
      word,
      level: 0,
      status: WordStatus.Known,
      addedDate: Date.now()
    });
  }
};

export const removeKnownWord = async (word: string) => {
  const existing = await db.vocab.where('word').equals(word).first();
  if (!existing?.id) return;
  if (existing.status === WordStatus.Known) {
    await db.vocab.delete(existing.id);
  }
};

export const addWordToLearning = async (
  word: string,
  level: number,
  translation: string,
  context: string,
  bookId: number
) => {
  await db.transaction('rw', db.vocab, async () => {
    const existing = await db.vocab.where('word').equals(word).first();
    if (existing) {
      if (existing.id) {
        await db.vocab.update(existing.id, {
          status: WordStatus.Learning,
          translation: translation || existing.translation,
          contextSentence: context || existing.contextSentence,
          bookId,
          level,
          addedDate: Date.now()
        });
      }
    } else {
      await db.vocab.add({
        word,
        level,
        status: WordStatus.Learning,
        translation,
        contextSentence: context,
        bookId,
        addedDate: Date.now()
      });
    }
  });
};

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

export const recordLookup = (word: string) =>
  db.transaction('rw', db.vocab, db.pending, async () => {
    word = normalizeWordKey(word);
    const w = await db.vocab.get({ word });
    if (w) await db.vocab.update(w.id, { lookupCount: (w.lookupCount ?? 0) + 1 });
    else await db.pending.put({ word, count: ((await db.pending.get(word))?.count ?? 0) + 1 });
  });

export const syncWordVocabStatus = async (
  raw: string,
  rating: KnownWordStatus,
  meta?: { translation?: string; context?: string; bookId?: number; bookTitle?: string; cfi?: string }
) => {
  const word = normalizeWordKey(raw.replace(/\s+/g, ' '));
  if (!word) return;
  return db.transaction(
    'rw',
    [db.vocab, db.ratings, db.vocabEvents, db.pending, db.annotations],
    async () => {
      const old = await db.vocab.get({ word });
      const stamp = Math.max(Date.now(), (old?.updatedAt ?? 0) + 1);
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
