import { getLemma } from './textProcessor';
import { StarDictSource } from '../types';

type StarDictStatus = 'idle' | 'indexing' | 'ready' | 'error';

type StarDictIndexEntry = {
  offset: number;
  size: number;
};

type StarDictCacheEntry = {
  index: ReturnType<typeof parseIdx>;
  dictUrl: string;
  fullDictionary?: ArrayBuffer;
};

const pending = new Map<string, Promise<void>>();
const decoder = new TextDecoder();
const starDictCache = new Map<string, StarDictCacheEntry>();
const starDictStatus = new Map<string, { state: StarDictStatus; error?: string }>();

const buildBasePath = (entry: StarDictSource) => {
  const base = import.meta.env?.BASE_URL || '/';
  const normalized = base.endsWith('/') ? base : `${base}/`;
  return `${normalized}public/${entry.folder}/${entry.baseName}`;
};

// The configured 32-bit StarDict index is ordered by case-insensitive headword.
// Keep one key per block instead of millions of JS strings and Map entries.
export const parseIdx = (buffer: ArrayBuffer) => {
  const bytes = new Uint8Array(buffer);
  const view = new DataView(buffer);
  const blocks: { word: string; offset: number }[] = [];
  let count = 0;
  for (let i = 0; i < bytes.length;) {
    const end = bytes.indexOf(0, i);
    if (end <= i || end + 9 > bytes.length) throw new Error('Invalid StarDict index');
    if (count++ % 128 === 0) {
      blocks.push({ word: decoder.decode(bytes.subarray(i, end)).toLowerCase(), offset: i });
    }
    i = end + 9;
  }
  if (!blocks.length) throw new Error('Empty StarDict index');

  return (key: string): StarDictIndexEntry | undefined => {
    let low = 0;
    let high = blocks.length;
    while (low + 1 < high) {
      const mid = (low + high) >>> 1;
      if (blocks[mid].word <= key) low = mid;
      else high = mid;
    }
    const limit = blocks[low + 1]?.offset ?? bytes.length;
    let found: StarDictIndexEntry | undefined;
    for (let i = blocks[low].offset; i < limit;) {
      const end = bytes.indexOf(0, i);
      const word = decoder.decode(bytes.subarray(i, end)).toLowerCase();
      if (word === key) {
        found = { offset: view.getUint32(end + 1), size: view.getUint32(end + 5) };
      }
      i = end + 9;
    }
    return found;
  };
};

const buildLookupKeys = (term: string, allowFallback: boolean) => {
  const keys: string[] = [];
  const trimmed = term.trim();
  if (!trimmed) return keys;
  const lower = trimmed.toLowerCase();
  keys.push(lower);
  if (allowFallback) {
    const lemma = getLemma(lower);
    if (lemma && !keys.includes(lemma)) {
      keys.push(lemma);
    }
    const firstToken = lower.split(/\s+/)[0];
    if (firstToken && !keys.includes(firstToken)) {
      keys.push(firstToken);
    }
    const firstLemma = getLemma(firstToken);
    if (firstLemma && !keys.includes(firstLemma)) {
      keys.push(firstLemma);
    }
  }
  return keys;
};

export const getStarDictStatus = (id: string): StarDictStatus => {
  return starDictStatus.get(id)?.state ?? 'idle';
};

export const getStarDictStatusMessage = (id: string) => {
  return starDictStatus.get(id)?.error;
};

export const loadStarDict = (entry: StarDictSource): Promise<void> => {
  if (starDictCache.has(entry.id)) return Promise.resolve();
  const running = pending.get(entry.id);
  if (running) return running;
  starDictStatus.set(entry.id, { state: 'indexing' });
  const basePath = buildBasePath(entry);
  const task = fetch(basePath + '.idx').then(async response => {
    if (!response.ok || response.headers.get('content-type')?.includes('text/html')) {
      throw new Error('Dictionary index unavailable');
    }
    const index = parseIdx(await response.arrayBuffer());
    starDictCache.set(entry.id, { index, dictUrl: basePath + '.dict' });
    starDictStatus.set(entry.id, { state: 'ready' });
  }).catch(error => {
    starDictStatus.set(entry.id, { state: 'error', error: String(error) });
    throw error;
  }).finally(() => pending.delete(entry.id));
  pending.set(entry.id, task);
  return task;
};

const readDefinition = async (
  cache: StarDictCacheEntry,
  { offset, size }: StarDictIndexEntry
): Promise<string | null> => {
  if (!Number.isInteger(offset) || !Number.isInteger(size) || offset < 0 || size < 0) {
    return null;
  }
  if (!size) return '';
  if (!cache.fullDictionary) {
    const response = await fetch(cache.dictUrl, {
      headers: { Range: `bytes=${offset}-${offset + size - 1}` }
    });
    if (!response.ok || response.headers.get('content-type')?.includes('text/html')) {
      throw new Error('Dictionary data unavailable');
    }
    const data = await response.arrayBuffer();
    if (response.status === 206) {
      if (data.byteLength !== size) throw new Error('Incomplete definition');
      return decoder.decode(data);
    }
    // Static hosts without byte ranges return the entire file.
    cache.fullDictionary = data;
  }
  if (offset > cache.fullDictionary.byteLength || size > cache.fullDictionary.byteLength - offset) {
    return null;
  }
  return decoder.decode(new Uint8Array(cache.fullDictionary, offset, size));
};

export const lookupStarDictDefinition = async (
  entry: StarDictSource,
  term: string,
  options?: { allowFallback?: boolean }
) => {
  const cached = starDictCache.get(entry.id);
  if (!cached) return null;
  const allowFallback = options?.allowFallback ?? true;
  const keys = buildLookupKeys(term, allowFallback);
  for (const key of keys) {
    const result = cached.index(key);
    if (!result) continue;
    return readDefinition(cached, result);
  }
  return null;
};
