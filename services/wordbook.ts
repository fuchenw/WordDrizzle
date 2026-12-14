import { KnownWordStatus, KnownWordsMap } from '../types';
import { getLemma } from './textProcessor';

const isKnownStatus = (value: unknown): value is KnownWordStatus => {
  return ['1', '2', '3', '4', '5', 'w', 'i'].includes(String(value));
};

const normalizeStatus = (value: unknown): KnownWordStatus | null => {
  if (typeof value === 'number' && Number.isInteger(value) && value >= 1 && value <= 5) {
    return String(value) as KnownWordStatus;
  }
  if (typeof value === 'string') {
    const lowered = value.toLowerCase();
    if (isKnownStatus(lowered)) {
      return lowered as KnownWordStatus;
    }
  }
  return null;
};

const normalizeTerm = (word: string) => /\s/.test(word.trim()) ? word.trim() : getLemma(word);

const parseKnownWords = (data: unknown): KnownWordsMap => {
  const map: KnownWordsMap = {};
  if (!data) return map;

  if (Array.isArray(data)) {
    data.forEach((item) => {
      if (!item || typeof item !== 'object') return;
      const record = item as Record<string, unknown>;
      const wordRaw = record.word ?? record.term ?? record.text;
      const statusRaw = record.status ?? record.level ?? record.value;
      if (typeof wordRaw !== 'string') return;
      const lemma = normalizeTerm(wordRaw);
      if (!lemma) return;
      const status = normalizeStatus(statusRaw);
      if (!status) return;
      map[lemma] = status;
    });
    return map;
  }

  if (typeof data === 'object') {
    const root = data as Record<string, unknown>;
    const entries = typeof root.words === 'object' && root.words ? root.words : root;
    Object.entries(entries as Record<string, unknown>).forEach(([word, value]) => {
      const lemma = normalizeTerm(word);
      if (!lemma) return;
      const status = normalizeStatus(value);
      if (!status) return;
      map[lemma] = status;
    });
  }

  return map;
};

const stripYamlComments = (line: string) => {
  let inSingle = false;
  let inDouble = false;
  for (let i = 0; i < line.length; i += 1) {
    const char = line[i];
    if (char === '"' && !inSingle) {
      inDouble = !inDouble;
      continue;
    }
    if (char === "'" && !inDouble) {
      inSingle = !inSingle;
      continue;
    }
    if (char === '#' && !inSingle && !inDouble) {
      return line.slice(0, i);
    }
  }
  return line;
};

const parseYamlScalar = (value: string) => {
  const trimmed = value.trim();
  if (!trimmed) return null;
  if ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
      (trimmed.startsWith("'") && trimmed.endsWith("'"))) {
    return trimmed.slice(1, -1);
  }
  if (/^-?\d+(\.\d+)?$/.test(trimmed)) {
    return Number(trimmed);
  }
  return trimmed;
};

const parseYamlWordbook = (raw: string) => {
  const map: Record<string, unknown> = {};
  const lines = raw.replace(/\r\n/g, '\n').split('\n');
  let inWordsBlock = false;
  let wordsIndent = 0;

  for (let i = 0; i < lines.length; i += 1) {
    const cleaned = stripYamlComments(lines[i]);
    if (!cleaned.trim()) continue;
    const indentMatch = cleaned.match(/^\s*/);
    const indent = indentMatch ? indentMatch[0].length : 0;
    const trimmed = cleaned.trim();

    if (inWordsBlock && indent <= wordsIndent) {
      inWordsBlock = false;
      i -= 1;
      continue;
    }

    if (inWordsBlock) {
      const splitIndex = trimmed.indexOf(':');
      if (splitIndex === -1) continue;
      const key = trimmed.slice(0, splitIndex).trim();
      const value = trimmed.slice(splitIndex + 1).trim();
      if (!key || !value) continue;
      map[key] = parseYamlScalar(value);
      continue;
    }

    if (trimmed === 'words:' || trimmed.startsWith('words:')) {
      inWordsBlock = true;
      wordsIndent = indent;
      continue;
    }

    if (indent > 0) continue;
    const splitIndex = trimmed.indexOf(':');
    if (splitIndex === -1) continue;
    const key = trimmed.slice(0, splitIndex).trim();
    const value = trimmed.slice(splitIndex + 1).trim();
    if (!key || !value) continue;
    map[key] = parseYamlScalar(value);
  }

  return { words: map };
};

export const normalizeWordbookFileName = (fileName?: string) => {
  const name = fileName?.trim();
  if (!name) return 'wordbook.yaml';
  if (name.toLowerCase().endsWith('.yaml') || name.toLowerCase().endsWith('.yml')) {
    return name;
  }
  if (name.toLowerCase().endsWith('.json')) {
    return name.replace(/\.json$/i, '.yaml');
  }
  return `${name}.yaml`;
};

export const formatWordbookYaml = (words: KnownWordsMap) => {
  const entries = Object.entries(words || {}).sort(([a], [b]) => a.localeCompare(b));
  const lines = [
    '# WordDrizzle Wordbook',
    '# Format: word: status (1-5, w, i)',
    'words:'
  ];
  entries.forEach(([word, status]) => {
    lines.push(`  ${word}: ${status}`);
  });
  return `${lines.join('\n')}\n`;
};

export const parseWordbookFile = (raw: string, fileName?: string) => {
  const trimmed = raw.trim();
  const json = fileName?.toLowerCase().endsWith('.json') || trimmed.startsWith('{') || trimmed.startsWith('[');
  const words = parseKnownWords(json ? JSON.parse(trimmed) : parseYamlWordbook(trimmed));
  if (!Object.keys(words).length) throw new Error('No valid wordbook entries');
  return words;
};
