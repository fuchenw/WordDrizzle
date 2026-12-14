import { DictEntry } from '../types';

let cachedDictionary: Record<string, DictEntry> | null = null;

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

export const getCachedDictionary = () => cachedDictionary;
