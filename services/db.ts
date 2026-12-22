import Dexie, { Table } from 'dexie';
import { SETTINGS_ID, normalizeSettings } from './settings';
import { Annotation, Book, KnownWordStatus, KnownWordsMap, UserSettingsRecord, VocabWord, WordLevel, WordStatus } from '../types';
import { normalizeWordKey, type VocabRow } from './nativeSync';

class WordDrizzleDB extends Dexie {
  books!: Table<Book>;
  vocab!: Table<VocabWord>;
  settings!: Table<UserSettingsRecord>;
  annotations!: Table<Annotation>;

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
  }
}

export const db = new WordDrizzleDB();

export const getUserSettings = async () =>
  normalizeSettings(await db.settings.get(SETTINGS_ID));

type SettingsPatch = Partial<UserSettingsRecord>;
export const updateUserSettings = (patch: SettingsPatch | ((current: UserSettingsRecord) => SettingsPatch)) =>
  db.transaction('rw', db.settings, async () => {
    const current = await getUserSettings();
    const updates = typeof patch === 'function' ? patch(current) : patch;
    const next = normalizeSettings({ ...current, ...updates });
    if ('knownWords' in updates && updates.knownWordsUpdatedAt === undefined) {
      next.knownWordsUpdatedAt = Math.max(Date.now(), current.knownWordsUpdatedAt + 1);
    }
    await db.settings.put(next);
    return next;
  });

export const setWordStatus = (word: string, status: KnownWordStatus) =>
  updateUserSettings(current => ({ knownWords: { ...current.knownWords, [word]: status } }));

export const addBookToLibrary = async (file: File, hash: string, title: string, author: string, coverUrl: string) => {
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

export const addWordToLearning = async (word: string, level: number, translation: string, context: string, bookId: number) => {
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

export const syncWordVocabStatus = async (
  word: string,
  status: KnownWordStatus,
  meta?: { translation?: string; context?: string; bookId?: number }
) => {
  const trimmed = word.trim();
  if (!trimmed) return;
  const translation = meta?.translation?.trim() || '';
  const context = meta?.context?.trim() || '';
  const bookId = meta?.bookId;
  if (status === '1' || status === '2' || status === '3' || status === '4') {
    const level = Number(status);
    if (typeof bookId === 'number') {
      await addWordToLearning(trimmed, level, translation, context, bookId);
      return;
    }
    await db.transaction('rw', db.vocab, async () => {
      const existing = await db.vocab.where('word').equals(trimmed).first();
      if (existing?.id) {
        await db.vocab.update(existing.id, {
          status: WordStatus.Learning,
          level,
          translation: translation || existing.translation,
          contextSentence: context || existing.contextSentence,
          addedDate: Date.now()
        });
      } else {
        await db.vocab.add({
          word: trimmed,
          level,
          status: WordStatus.Learning,
          translation,
          contextSentence: context,
          addedDate: Date.now()
        });
      }
    });
    return;
  }
  const nextStatus = status === 'i' ? WordStatus.Ignored : WordStatus.Known;
  const level = (status === '5' ? 5 : 0) as WordLevel;
  await db.transaction('rw', db.vocab, async () => {
    const existing = await db.vocab.where('word').equals(trimmed).first();
    if (existing?.id) {
      await db.vocab.update(existing.id, {
        status: nextStatus,
        level,
        translation: translation || existing.translation,
        contextSentence: context || existing.contextSentence,
        bookId: typeof bookId === 'number' ? bookId : existing.bookId,
        addedDate: Date.now()
      });
    } else {
      await db.vocab.add({
        word: trimmed,
        level,
        status: nextStatus,
        translation,
        contextSentence: context,
        bookId,
        addedDate: Date.now()
      });
    }
  });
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

export const applyNativeSyncVocab = async (rows: VocabRow[]) => {
  await db.transaction('rw', db.settings, db.vocab, db.books, async () => {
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
      if (existing?.id) {
        const nextContext = row.context_sentence !== null ? row.context_sentence : existing.contextSentence;
        const nextBookId = mappedBookId !== undefined ? mappedBookId : existing.bookId;
        const nextAddedDate = row.updated_at > 0 ? row.updated_at : existing.addedDate;
        await db.vocab.update(existing.id, {
          status: nextStatus,
          level: nextLevel,
          contextSentence: nextContext,
          bookId: nextBookId,
          addedDate: nextAddedDate
        });
      } else if (nextStatus === WordStatus.Learning || row.context_sentence !== null) {
        const added: VocabWord = {
          word: row.word_key,
          level: nextLevel,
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
  });
};

export const getKnownWordsSet = async (): Promise<Set<string>> => {
  const words = await db.vocab.where('status').equals(WordStatus.Known).toArray();
  return new Set(words.map(w => w.word));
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
