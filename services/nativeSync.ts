export type SourcePlatform = 'web' | 'ios9-native' | 'ios9-html';
export type Rating = '1' | '2' | '3' | '4' | '5' | 'w' | 'i';

export interface VocabRow {
  word_key: string;
  rating: Rating;
  context_sentence: string | null;
  book_id: string | null;
  chapter_index: number | null;
  char_offset: number | null;
  updated_at: number;
}

export interface ProgressRow {
  book_id: string;
  chapter_index: number;
  para_index: number;
  char_offset: number;
  updated_at: number;
}

export interface NativeSyncDocument {
  format_version: 1;
  exported_at: string;
  source_platform: SourcePlatform;
  vocab: VocabRow[];
  reading_progress: ProgressRow[];
}

export type NativeSyncBackup = Readonly<Omit<NativeSyncDocument, 'vocab' | 'reading_progress'>> & {
  readonly vocab: readonly Readonly<VocabRow>[];
  readonly reading_progress: readonly Readonly<ProgressRow>[];
};

type ConflictReason = 'newer-incoming' | 'newer-local' | 'same-timestamp';
type RowConflict<Table, Row> = {
  table: Table;
  key: string;
  reason: ConflictReason;
  winner: 'incoming' | 'local';
  local: Row;
  incoming: Row;
};
export type NativeSyncConflict = RowConflict<'vocab', VocabRow> | RowConflict<'reading_progress', ProgressRow>;

export interface NativeSyncMerge {
  merged: NativeSyncDocument;
  backup: NativeSyncBackup;
  /** Contains potentially sensitive row data. Keep local; do not send to telemetry. */
  conflicts: NativeSyncConflict[];
}

function invalid(path: string, message: string): never {
  // Error messages report a field, never the user's actual vocabulary or reading records.
  throw new TypeError('Native sync v1: ' + path + ': ' + message);
}

function record(value: unknown, path: string, keys: string[]): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return invalid(path, 'expected an object');
  const prototype: unknown = Object.getPrototypeOf(value);
  if (prototype !== Object.prototype && prototype !== null) return invalid(path, 'expected a plain JSON object');
  if (Reflect.ownKeys(value).length !== keys.length || !keys.every(key => {
    const property = Object.getOwnPropertyDescriptor(value, key);
    return property?.enumerable && Object.hasOwn(property, 'value');
  })) return invalid(path, 'missing or extra fields');
  return value as Record<string, unknown>;
}

function safeInteger(value: unknown, path: string): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
    return invalid(path, 'expected a nonnegative safe integer');
  }
  return value === 0 ? 0 : value;
}

function text(value: unknown, path: string): string {
  if (typeof value !== 'string' ||
      /\u0000|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:^|[^\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(value)) {
    return invalid(path, 'expected Unicode text without NUL');
  }
  return value;
}

function utcTimestamp(value: unknown): string {
  if (typeof value !== 'string') {
    return invalid('exported_at', 'expected an ISO UTC timestamp');
  }
  const match = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(\.\d{3})?Z$/.exec(value);
  if (!match || match[0] !== value) return invalid('exported_at', 'expected an ISO UTC timestamp');
  const canonical = match[1] + (match[2] || '.000') + 'Z';
  const date = new Date(value);
  if (!Number.isFinite(date.getTime()) || date.toISOString() !== canonical) {
    return invalid('exported_at', 'expected a real UTC date and time');
  }
  return value;
}

function bookId(value: unknown, path: string): string {
  if (typeof value !== 'string' || value.length !== 64 || /[^0-9a-f]/.test(value)) {
    return invalid(path, 'expected a lowercase SHA-256 book ID');
  }
  return value;
}

export function normalizeWordKey(word: string): string {
  return word.normalize('NFC').trim().toLowerCase().normalize('NFC');
}

function vocabRow(value: unknown, path: string): VocabRow {
  const row = record(value, path, [
    'word_key', 'rating', 'context_sentence', 'book_id', 'chapter_index', 'char_offset', 'updated_at'
  ]);
  const key = text(row.word_key, path + '.word_key');
  if (!key || key !== normalizeWordKey(key)) return invalid(path + '.word_key', 'expected a canonical word key');
  const rating = row.rating;
  if (rating !== '1' && rating !== '2' && rating !== '3' && rating !== '4' &&
      rating !== '5' && rating !== 'w' && rating !== 'i') return invalid(path + '.rating', 'unsupported rating');
  const hasBook = row.book_id !== null;
  if (!hasBook && (row.chapter_index !== null || row.char_offset !== null)) {
    return invalid(path, 'anchor fields must be all present or all null');
  }
  return {
    word_key: key,
    rating,
    context_sentence: row.context_sentence === null ? null : text(row.context_sentence, path + '.context_sentence'),
    book_id: hasBook ? bookId(row.book_id, path + '.book_id') : null,
    chapter_index: hasBook ? safeInteger(row.chapter_index, path + '.chapter_index') : null,
    char_offset: hasBook ? safeInteger(row.char_offset, path + '.char_offset') : null,
    updated_at: safeInteger(row.updated_at, path + '.updated_at')
  };
}

function progressRow(value: unknown, path: string): ProgressRow {
  const row = record(value, path, ['book_id', 'chapter_index', 'para_index', 'char_offset', 'updated_at']);
  return {
    book_id: bookId(row.book_id, path + '.book_id'),
    chapter_index: safeInteger(row.chapter_index, path + '.chapter_index'),
    para_index: safeInteger(row.para_index, path + '.para_index'),
    char_offset: safeInteger(row.char_offset, path + '.char_offset'),
    updated_at: safeInteger(row.updated_at, path + '.updated_at')
  };
}

const wordKey = (row: VocabRow) => row.word_key;
const progressKey = (row: ProgressRow) => row.book_id;
const ordinal = (a: string, b: string) => a < b ? -1 : a > b ? 1 : 0;

function rows<Row>(
  value: unknown, table: string, validateRow: (row: unknown, path: string) => Row, key: (row: Row) => string
): Row[] {
  if (!Array.isArray(value)) return invalid(table, 'expected an array');
  const keys = new Set<string>();
  const result: Row[] = [];
  for (let i = 0; i < value.length; i++) {
    const path = table + '[' + i + ']';
    const item = Object.getOwnPropertyDescriptor(value, i);
    if (!item?.enumerable || !Object.hasOwn(item, 'value')) return invalid(path, 'expected an array row');
    const row = validateRow(item.value, path);
    const id = key(row);
    if (keys.has(id)) return invalid(path, 'duplicate primary key');
    keys.add(id);
    result.push(row);
  }
  return result.sort((a, b) => ordinal(key(a), key(b)));
}

/** Decode and copy all rows, or reject the whole document without applying any changes. */
export function validateNativeSync(value: unknown): NativeSyncDocument {
  const top = record(value, '$', ['format_version', 'exported_at', 'source_platform', 'vocab', 'reading_progress']);
  if (top.format_version !== 1) return invalid('format_version', 'unsupported version');
  const platform = top.source_platform;
  if (platform !== 'web' && platform !== 'ios9-native' && platform !== 'ios9-html') {
    return invalid('source_platform', 'unsupported platform');
  }
  return {
    format_version: 1,
    exported_at: utcTimestamp(top.exported_at),
    source_platform: platform,
    vocab: rows(top.vocab, 'vocab', vocabRow, wordKey),
    reading_progress: rows(top.reading_progress, 'reading_progress', progressRow, progressKey)
  };
}

// JSON.parse validates the syntax but keeps only the last value of a repeated field.
// Run a token scan over already valid JSON to reject that ambiguity, even for escaped names.
function rejectRepeatedFields(raw: string): void {
  const scopes: Set<string>[] = [];
  for (const token of raw.matchAll(/("(?:\\.|[^"\\])*")(\s*:)?|[{}]/g)) {
    if (token[0] === '{') scopes.push(new Set());
    else if (token[0] === '}') scopes.pop();
    else if (token[2]) {
      const name = JSON.parse(token[1]) as string;
      const fields = scopes[scopes.length - 1];
      if (fields.has(name)) invalid('$', 'duplicate object field');
      fields.add(name);
    }
  }
}

export function parseNativeSync(raw: string): NativeSyncDocument {
  if (typeof raw !== 'string') return invalid('$', 'expected JSON text');
  let parsed: unknown;
  try { parsed = JSON.parse(raw); } catch { return invalid('$', 'malformed JSON'); }
  rejectRepeatedFields(raw);
  return validateNativeSync(parsed);
}

/** Serializes a detached, validated document in deterministic key and row order. */
export function serializeNativeSync(document: NativeSyncBackup): string {
  return JSON.stringify(validateNativeSync(document), null, 2) + '\n';
}

function mergeRows<Table extends string, Row extends { updated_at: number }>(
  table: Table, local: Row[], incoming: Row[], keyFor: (row: Row) => string
) {
  const byKey = new Map(local.map(row => [keyFor(row), row]));
  const conflicts: RowConflict<Table, Row>[] = [];
  for (const row of incoming) {
    const key = keyFor(row);
    const old = byKey.get(key);
    if (old === undefined) {
      byKey.set(key, row);
    } else {
      // Prior validation fixes both shape and field order, making equality cheap and stable.
      if (JSON.stringify(old) === JSON.stringify(row)) continue;
      const newerIncoming = row.updated_at > old.updated_at;
      const reason = newerIncoming ? 'newer-incoming'
        : row.updated_at === old.updated_at ? 'same-timestamp' : 'newer-local';
      if (newerIncoming) byKey.set(key, row);
      conflicts.push({ table, key, reason, winner: newerIncoming ? 'incoming' : 'local',
        local: { ...old }, incoming: { ...row } });
    }
  }
  return { rows: [...byKey.values()].sort((a, b) => ordinal(keyFor(a), keyFor(b))), conflicts };
}

function backupOf(local: NativeSyncDocument): NativeSyncBackup {
  return Object.freeze({
    ...local,
    vocab: Object.freeze(local.vocab.map(row => Object.freeze({ ...row }))),
    reading_progress: Object.freeze(local.reading_progress.map(row => Object.freeze({ ...row })))
  });
}

/**
 * Pure import plan. Persist the backup before writing merged rows in a transaction.
 * A tie keeps the destination's record and is logged. Missing incoming rows never delete.
 * Caller supplies fresh export metadata only when exporting the resulting state.
 */
export function mergeNativeSync(local: NativeSyncBackup, incoming: NativeSyncBackup | string): NativeSyncMerge {
  const current = validateNativeSync(local);
  const remote = typeof incoming === 'string' ? parseNativeSync(incoming) : validateNativeSync(incoming);
  const backup = backupOf(current);
  const vocab = mergeRows('vocab', current.vocab, remote.vocab, wordKey);
  const progress = mergeRows('reading_progress', current.reading_progress, remote.reading_progress, progressKey);
  return {
    merged: { ...current, vocab: vocab.rows, reading_progress: progress.rows },
    backup,
    conflicts: [...vocab.conflicts, ...progress.conflicts]
  };
}

/** Restoring is explicit replacement, not a timestamp merge. */
export function restoreNativeSync(backup: NativeSyncBackup): NativeSyncDocument {
  return validateNativeSync(backup);
}
