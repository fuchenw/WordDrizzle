import Dexie, { Table } from 'dexie';
import { SETTINGS_ID, normalizeSettings } from './settings';
import { Annotation, Book, KnownWordStatus, UserSettingsRecord, VocabWord, WordStatus } from '../types';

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
  const existing = await db.vocab.where('word').equals(word).first();
  if (existing) {
    if (existing.id) {
      await db.vocab.update(existing.id, { status: WordStatus.Learning, translation, contextSentence: context, bookId, level });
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
