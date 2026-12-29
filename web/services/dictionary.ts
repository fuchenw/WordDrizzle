import { DictEntry, WordLevel } from '../types';

export type FrequencyTable = Record<string, number>;

let cachedDictionary: Record<string, DictEntry> | null = null;
let cachedFrequencyTable: FrequencyTable | null = null;
let cachedFrequencyLoaded = false;
let cachedHasEntries = false;

export const rankToWordLevel = (rank?: number): WordLevel => {
  if (typeof rank !== 'number' || !Number.isFinite(rank) || rank <= 0) {
    return WordLevel.Rare;
  }
  if (rank <= 3000) return WordLevel.Foundational;
  if (rank <= 6000) return WordLevel.Intermediate;
  if (rank <= 10000) return WordLevel.Advanced;
  if (rank <= 20000) return WordLevel.Expert;
  return WordLevel.Rare;
};

export const getFrequencyRank = (
  word: string,
  frequencyTable?: FrequencyTable | null
): number | undefined => {
  if (!frequencyTable) return undefined;
  const key = word.trim().toLowerCase();
  if (!key || !Object.hasOwn(frequencyTable, key)) return undefined;
  const rank = frequencyTable[key];
  return typeof rank === 'number' && Number.isInteger(rank) && rank > 0 ? rank : undefined;
};

export const hasFrequencyEntries = (frequencyTable?: FrequencyTable | null): boolean => {
  if (!frequencyTable) return false;
  // Avoid enumerating the entire loaded table on every token in a chapter.
  if (frequencyTable === cachedFrequencyTable) return cachedHasEntries;
  for (const _ in frequencyTable) {
    if (Object.hasOwn(frequencyTable, _)) return true;
  }
  return false;
};

export const resolveWordLevel = (
  word: string,
  entry?: DictEntry,
  frequencyTable?: FrequencyTable | null
): WordLevel | undefined => {
  if (hasFrequencyEntries(frequencyTable)) {
    return rankToWordLevel(getFrequencyRank(word, frequencyTable));
  }
  if (!entry) return undefined;
  if (typeof entry.rank === 'number' && entry.rank > 0) {
    return rankToWordLevel(entry.rank);
  }
  return entry.level;
};

export const loadDictionary = async () => {
  if (cachedDictionary) return cachedDictionary;
  try {
    const response = await fetch(import.meta.env.BASE_URL + 'public/data/coca20000.json');
    if (!response.ok) {
      throw new Error(`Failed to load dictionary: ${response.status}`);
    }
    const data = (await response.json()) as Record<string, DictEntry>;
    cachedDictionary = data;
    return data;
  } catch {
    // Dictionaries are optional local resources. Reading and ratings still work.
    cachedDictionary = {};
    return cachedDictionary;
  }
};

export const loadFrequencyTable = async (): Promise<FrequencyTable> => {
  if (cachedFrequencyLoaded && cachedFrequencyTable) return cachedFrequencyTable;
  try {
    const response = await fetch(import.meta.env.BASE_URL + 'public/data/frequency.json');
    if (!response.ok) {
      throw new Error(`Failed to load frequency table: ${response.status}`);
    }
    const raw = (await response.json()) as unknown;
    const parsed: FrequencyTable = Object.create(null);
    if (raw && typeof raw === 'object' && !Array.isArray(raw)) {
      for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
        const lower = key.trim().toLowerCase();
        if (lower && typeof value === 'number' && Number.isInteger(value) && value > 0) {
          parsed[lower] = value;
        }
      }
    }
    cachedFrequencyTable = parsed;
    cachedHasEntries = Object.keys(parsed).length > 0;
    cachedFrequencyLoaded = true;
    return parsed;
  } catch {
    cachedFrequencyTable = Object.create(null);
    cachedFrequencyLoaded = true;
    return cachedFrequencyTable;
  }
};

export const getCachedDictionary = () => cachedDictionary;
export const getCachedFrequencyTable = () => cachedFrequencyTable;
