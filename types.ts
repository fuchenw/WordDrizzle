export interface Book {
  id?: number;
  hash: string;
  title: string;
  author?: string;
  coverUrl?: string; // Data URL
  data: ArrayBuffer; // Raw EPUB data
  lastCfi: string; // Current reading position
  addedDate: number;
}

export enum WordLevel {
  Foundational = 0, // 1-3k
  Intermediate = 1, // 3-6k
  Advanced = 2,     // 6-10k
  Expert = 3,       // 10-20k
  Rare = 4          // 20k+ or unranked
}

export type KnownWordStatus = '1' | '2' | '3' | '4' | '5' | 'w' | 'i';

export type KnownWordsMap = Record<string, KnownWordStatus>;

export interface HighlightPalette {
  id: string;
  label: string;
  colors: string[];
}

export interface StarDictSource {
  id: string;
  label: string;
  folder: string;
  baseName: string;
}

export enum WordStatus {
  Unknown = 'unknown',
  Learning = 'learning',
  Known = 'known',
  Ignored = 'ignored'
}

export interface VocabWord {
  id?: number;
  rating?: KnownWordStatus;
  lookupCount?: number;
  updatedAt?: number;
  bookTitle?: string;
  sourceHash?: string;
  chapterIndex?: number;
  charOffset?: number;
  word: string; // The lemma (root form)
  level: WordLevel;
  status: WordStatus;
  translation?: string;
  contextSentence?: string;
  bookId?: number;
  addedDate: number;
}

export interface UserSettings {
  readerTheme: 'paper' | 'white' | 'night';
  lookupFontSize: number;
  glossHideMode: 0 | 1 | 2;
  speechAccent: 'en-US' | 'en-GB';
  speechRate: number;
  lastCsvExportAt: number;
  userLevel: WordLevel | -1; // Hide through this band. -1 shows all bands.
  showRuby: boolean;
  showHighlights: boolean;
  showKnownHighlights: boolean;
  targetLang: string;
  translationFontSize: number; // em scale for ruby text
  translationColor: string; // hex or CSS color
  highlightColors: string[]; // 5-level palette
  knownHighlightColors: string[]; // palette for wordbook (1-5, w, i)
  customHighlightPalettes: HighlightPalette[];
  customKnownHighlightPalettes: HighlightPalette[];
  shortcutShowRuby: string;
  shortcutShowHighlights: string;
  shortcutShowKnownHighlights: string;
  knownWordsFileName: string;
  knownWords: KnownWordsMap;
  knownWordsUpdatedAt: number;
  activeDictionaryId: string;
}

export interface UserSettingsRecord extends UserSettings {
  id: string;
}

export interface Annotation {
  id?: number;
  bookId: number;
  cfiRange: string;
  text: string;
  type: 'phrase';
  status?: KnownWordStatus;
  addedDate: number;
}

// Mock Dictionary Entry
export interface DictEntry {
  rank?: number;
  lemma: string;
  level: WordLevel;
  definition: string;
}
