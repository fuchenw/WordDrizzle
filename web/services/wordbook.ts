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
  const map: KnownWordsMap = Object.create(null);
  if (!data) return {};

  const assign = (rawWord: string, rawStatus: unknown) => {
    const lemma = normalizeTerm(rawWord);
    if (!lemma) return;
    const status = normalizeStatus(rawStatus);
    if (!status) return;
    map[lemma] = status;
  };

  if (Array.isArray(data)) {
    data.forEach((item) => {
      if (!item || typeof item !== 'object') return;
      const record = item as Record<string, unknown>;
      const wordRaw = record.word ?? record.term ?? record.text;
      const statusRaw = record.status ?? record.level ?? record.value;
      if (typeof wordRaw !== 'string') return;
      assign(wordRaw, statusRaw);
    });
  } else if (typeof data === 'object') {
    const root = data as Record<string, unknown>;
    const entries = typeof root.words === 'object' && root.words && !Array.isArray(root.words)
      ? root.words
      : root;
    Object.entries(entries as Record<string, unknown>).forEach(([word, value]) => {
      assign(word, value);
    });
  }

  const result: KnownWordsMap = {};
  for (const key of Object.keys(map)) {
    Object.defineProperty(result, key, {
      value: map[key],
      enumerable: true,
      writable: true,
      configurable: true
    });
  }
  return result;
};

const stripYamlComments = (line: string) => {
  let inSingle = false;
  let inDouble = false;
  for (let i = 0; i < line.length; i += 1) {
    const char = line[i];
    if (inDouble) {
      if (char === '\\') {
        i += 1;
        continue;
      }
      if (char === '"') {
        inDouble = false;
      }
      continue;
    }
    if (inSingle) {
      if (char === "'") {
        if (line[i + 1] === "'") {
          i += 1;
        } else {
          inSingle = false;
        }
      }
      continue;
    }
    if (char === '"') {
      inDouble = true;
      continue;
    }
    if (char === "'") {
      inSingle = true;
      continue;
    }
    if (char === '#') {
      return line.slice(0, i);
    }
  }
  return line;
};

const parseYamlScalar = (value: string) => {
  const trimmed = value.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith('"') && trimmed.endsWith('"') && trimmed.length >= 2) {
    try {
      return JSON.parse(trimmed) as string;
    } catch {
      return trimmed.slice(1, -1);
    }
  }
  if (trimmed.startsWith("'") && trimmed.endsWith("'") && trimmed.length >= 2) {
    return trimmed.slice(1, -1).replace(/''/g, "'");
  }
  if (/^-?\d+(\.\d+)?$/.test(trimmed)) {
    return Number(trimmed);
  }
  return trimmed;
};

const splitYamlEntry = (trimmed: string): [string, string] | null => {
  if (trimmed.startsWith('"')) {
    let end = -1;
    for (let i = 1; i < trimmed.length; i += 1) {
      if (trimmed[i] === '\\') {
        i += 1;
        continue;
      }
      if (trimmed[i] === '"') {
        end = i;
        break;
      }
    }
    if (end === -1) return null;
    const after = trimmed.slice(end + 1);
    const colonOffset = after.search(/\S/);
    if (colonOffset === -1 || after[colonOffset] !== ':') return null;
    const rawKey = trimmed.slice(0, end + 1);
    let key: string;
    try {
      key = JSON.parse(rawKey) as string;
    } catch {
      return null;
    }
    const value = after.slice(colonOffset + 1).trim();
    return [key, value];
  }

  if (trimmed.startsWith("'")) {
    let end = -1;
    for (let i = 1; i < trimmed.length; i += 1) {
      if (trimmed[i] === "'") {
        if (trimmed[i + 1] === "'") {
          i += 1;
        } else {
          end = i;
          break;
        }
      }
    }
    if (end === -1) return null;
    const after = trimmed.slice(end + 1);
    const colonOffset = after.search(/\S/);
    if (colonOffset === -1 || after[colonOffset] !== ':') return null;
    const key = trimmed.slice(1, end).replace(/''/g, "'");
    const value = after.slice(colonOffset + 1).trim();
    return [key, value];
  }

  const splitIndex = trimmed.indexOf(':');
  if (splitIndex === -1) return null;
  const key = trimmed.slice(0, splitIndex).trim();
  const value = trimmed.slice(splitIndex + 1).trim();
  return [key, value];
};

const isWordsBlockHeader = (trimmed: string) =>
  trimmed === 'words:' || /^words:\s+#/.test(trimmed);

const parseYamlWordbook = (raw: string) => {
  const map: Record<string, unknown> = Object.create(null);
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
      const entry = splitYamlEntry(trimmed);
      if (!entry) continue;
      const [key, value] = entry;
      if (!key || !value) continue;
      map[key] = parseYamlScalar(value);
      continue;
    }

    if (isWordsBlockHeader(trimmed)) {
      inWordsBlock = true;
      wordsIndent = indent;
      continue;
    }

    if (indent > 0) continue;
    const entry = splitYamlEntry(trimmed);
    if (!entry) continue;
    const [key, value] = entry;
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

const formatYamlKey = (key: string) => {
  const needsQuotes =
    key.length === 0 ||
    /^\s|\s$/.test(key) ||
    /[:#"'\\[\]{},!&*|>?@`%\-\r\n\t\u0000-\u001f\u007f]/.test(key);
  return needsQuotes ? JSON.stringify(key) : key;
};

export const formatWordbookYaml = (words: KnownWordsMap) => {
  const entries = Object.entries(words || {}).sort(([a], [b]) => a.localeCompare(b));
  const lines = [
    '# WordDrizzle Vocabulary',
    '# Format: word: status (1-5, w, i)',
    'words:'
  ];
  entries.forEach(([word, status]) => {
    lines.push(`  ${formatYamlKey(word)}: ${status}`);
  });
  return `${lines.join('\n')}\n`;
};

export const parseWordbookFile = (raw: string, fileName?: string) => {
  const trimmed = raw.trim();
  const json = fileName?.toLowerCase().endsWith('.json') || trimmed.startsWith('{') || trimmed.startsWith('[');
  if(json) throw new Error('JSON learning files must use the V3 Learning Records entry. Import ratings accepts YAML only.');
  const words = parseKnownWords(parseYamlWordbook(trimmed));
  if (!Object.keys(words).length) throw new Error('No valid wordbook entries');
  return words;
};
