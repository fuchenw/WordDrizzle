export type SourcePlatform = 'web' | 'ios9-native' | 'ios9-html';
export type Rating = '1' | '2' | '3' | '4' | '5' | 'w' | 'i';

export interface VocabRow {
  word_key: string;
  lookup_count?: number; // v2 only; omitted on legacy input.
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

export interface NativeSyncV1 {
  format_version: 1;
  exported_at: string;
  source_platform: SourcePlatform;
  vocab: VocabRow[];
  reading_progress: ProgressRow[];
}

export interface FolderRow {
  folder_id: string; name: string; sort_order: number; created_at: number;
}
export interface BookMetaRow {
  book_id: string; folder_id: string | null; cover_cached: 0 | 1;
  last_opened_at: number; vocab_rate: number | null;
}
export interface VocabEventRow {
  id: number; word_key: string; old_rating: Rating | null;
  new_rating: Rating; book_id: string | null; created_at: number;
}
export interface ReadingSessionRow {
  id: number; book_id: string; date_key: string; duration_sec: number; chars_read: number;
}
export interface BookmarkRow {
  bookmark_id: string; book_id: string; chapter_id: number;
  char_offset: number; note: string | null; created_at: number;
}

// The wire may omit any extension array. Validation materializes empty arrays
// so callers can iterate a complete, detached v2 document without special cases.
export interface NativeSyncV2 extends Omit<NativeSyncV1, 'format_version'> {
  format_version: 2;
  folders: FolderRow[];
  book_meta: BookMetaRow[];
  vocab_events: VocabEventRow[];
  reading_sessions: ReadingSessionRow[];
  bookmarks: BookmarkRow[];
}
export type NativeSyncDocument = NativeSyncV1 | NativeSyncV2;
type Snapshot<T> = {
  readonly [K in keyof T]: T[K] extends (infer Row)[] ? readonly Readonly<Row>[] : T[K]
};
export type NativeSyncBackup = Snapshot<NativeSyncV1> | Snapshot<NativeSyncV2>;

type ConflictReason = 'newer-incoming' | 'newer-local' | 'same-timestamp';
type RowConflict<Table, Row> = {
  table: Table;
  key: string;
  reason: ConflictReason;
  winner: 'incoming' | 'local';
  local: Row;
  incoming: Row;
};
export type NativeSyncConflict = RowConflict<'vocab', VocabRow> | RowConflict<'reading_progress', ProgressRow>
  | RowConflict<'folders', FolderRow> | RowConflict<'book_meta', BookMetaRow> | RowConflict<'bookmarks', BookmarkRow>;

export interface NativeSyncMerge {
  merged: NativeSyncDocument;
  backup: NativeSyncBackup;
  /** Contains potentially sensitive row data. Keep local; do not send to telemetry. */
  conflicts: NativeSyncConflict[];
}

function invalid(path: string, message: string): never {
  // Error messages report a field, never the user's actual vocabulary or reading records.
  throw new TypeError('Native sync: ' + path + ': ' + message);
}

function record(value: unknown, path: string, keys: string[], optional: string[] = []): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return invalid(path, 'expected an object');
  const prototype: unknown = Object.getPrototypeOf(value);
  if (prototype !== Object.prototype && prototype !== null) return invalid(path, 'expected a plain JSON object');
  keys = keys.concat(optional.filter(key => Object.hasOwn(value, key)));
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

function canonicalKey(value: unknown, path: string): string {
  const key = text(value, path);
  if (!key || key !== normalizeWordKey(key)) return invalid(path, 'expected a canonical word key');
  return key;
}

function checkedRating(value: unknown, path: string): Rating {
  if (value !== '1' && value !== '2' && value !== '3' && value !== '4' &&
      value !== '5' && value !== 'w' && value !== 'i') return invalid(path, 'unsupported rating');
  return value;
}

function vocabRow(value: unknown, path: string, version: 1 | 2): VocabRow {
  const row = record(value, path, [
    'word_key', 'rating', 'context_sentence', 'book_id', 'chapter_index', 'char_offset', 'updated_at'
  ], version === 2 ? ['lookup_count'] : []);
  const hasBook = row.book_id !== null;
  if (!hasBook && (row.chapter_index !== null || row.char_offset !== null)) {
    return invalid(path, 'anchor fields must be all present or all null');
  }
  return {
    word_key: canonicalKey(row.word_key, path + '.word_key'),
    rating: checkedRating(row.rating, path + '.rating'),
    context_sentence: row.context_sentence === null ? null : text(row.context_sentence, path + '.context_sentence'),
    book_id: hasBook ? bookId(row.book_id, path + '.book_id') : null,
    chapter_index: hasBook ? safeInteger(row.chapter_index, path + '.chapter_index') : null,
    char_offset: hasBook ? safeInteger(row.char_offset, path + '.char_offset') : null,
    updated_at: safeInteger(row.updated_at, path + '.updated_at'),
    ...(version === 2 ? { lookup_count: Object.hasOwn(row, 'lookup_count')
      ? safeInteger(row.lookup_count, path + '.lookup_count') : 0 } : {})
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

function nonblank(value: unknown, path: string) {
  const name = text(value, path);
  return name.trim() ? name : invalid(path, 'expected nonblank text');
}

function historyId(value: unknown, path: string) {
  return safeInteger(value, path) || invalid(path, 'expected a positive ID');
}

function folderRow(value: unknown, path: string): FolderRow {
  const r = record(value, path, ['folder_id', 'name', 'sort_order', 'created_at']);
  return {
    folder_id: nonblank(r.folder_id, path + '.folder_id'),
    name: nonblank(r.name, path + '.name'),
    sort_order: safeInteger(r.sort_order, path + '.sort_order'),
    created_at: safeInteger(r.created_at, path + '.created_at')
  };
}

function bookMetaRow(value: unknown, path: string): BookMetaRow {
  const r = record(value, path, ['book_id', 'folder_id', 'cover_cached', 'last_opened_at', 'vocab_rate']);
  const rate = r.vocab_rate;
  if (rate !== null && !(typeof rate === 'number' && rate >= 0 && rate <= 1)) {
    return invalid(path + '.vocab_rate', 'expected a fraction or null');
  }
  if (r.cover_cached !== 0 && r.cover_cached !== 1) return invalid(path + '.cover_cached', 'expected 0 or 1');
  return {
    book_id: bookId(r.book_id, path + '.book_id'),
    folder_id: r.folder_id === null ? null : nonblank(r.folder_id, path + '.folder_id'),
    cover_cached: r.cover_cached === 1 ? 1 : 0,
    last_opened_at: safeInteger(r.last_opened_at, path + '.last_opened_at'),
    vocab_rate: typeof rate === 'number' ? Math.max(0, rate) : null
  };
}

function eventRow(value: unknown, path: string): VocabEventRow {
  const r = record(value, path, ['id', 'word_key', 'old_rating', 'new_rating', 'book_id', 'created_at']);
  return {
    id: historyId(r.id, path + '.id'),
    word_key: canonicalKey(r.word_key, path + '.word_key'),
    old_rating: r.old_rating === null ? null : checkedRating(r.old_rating, path + '.old_rating'),
    new_rating: checkedRating(r.new_rating, path + '.new_rating'),
    book_id: r.book_id === null ? null : bookId(r.book_id, path + '.book_id'),
    created_at: safeInteger(r.created_at, path + '.created_at')
  };
}

function sessionRow(value: unknown, path: string): ReadingSessionRow {
  const r = record(value, path, ['id', 'book_id', 'date_key', 'duration_sec', 'chars_read']);
  const date = text(r.date_key, path + '.date_key');
  const day = new Date(date + 'T00:00:00Z');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || date.startsWith('0000') ||
      !Number.isFinite(day.getTime()) || day.toISOString().slice(0, 10) !== date) {
    return invalid(path + '.date_key', 'expected a Gregorian date YYYY-MM-DD');
  }
  return {
    id: historyId(r.id, path + '.id'),
    book_id: bookId(r.book_id, path + '.book_id'),
    date_key: date,
    duration_sec: safeInteger(r.duration_sec, path + '.duration_sec'),
    chars_read: safeInteger(r.chars_read, path + '.chars_read')
  };
}

function bookmarkRow(value: unknown, path: string): BookmarkRow {
  const r = record(value, path, ['bookmark_id', 'book_id', 'chapter_id', 'char_offset', 'note', 'created_at']);
  return {
    bookmark_id: nonblank(r.bookmark_id, path + '.bookmark_id'),
    book_id: bookId(r.book_id, path + '.book_id'),
    chapter_id: safeInteger(r.chapter_id, path + '.chapter_id'),
    char_offset: safeInteger(r.char_offset, path + '.char_offset'),
    note: r.note === null ? null : text(r.note, path + '.note'),
    created_at: safeInteger(r.created_at, path + '.created_at')
  };
}

const wordKey = (row: VocabRow) => row.word_key;
const progressKey = (row: ProgressRow) => row.book_id;
const ordinal = (a: string | number, b: string | number) => a < b ? -1 : a > b ? 1 : 0;

function rows<Row>(
  value: unknown, table: string, validateRow: (row: unknown, path: string) => Row, key: (row: Row) => string | number
): Row[] {
  if (!Array.isArray(value)) return invalid(table, 'expected an array');
  const keys = new Set<string | number>();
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
  const version: unknown = value && typeof value === 'object'
    ? Object.getOwnPropertyDescriptor(value, 'format_version')?.value : undefined;
  if (version !== 1 && version !== 2) return invalid('format_version', 'unsupported version');
  const top = record(value, '$', ['format_version', 'exported_at', 'source_platform', 'vocab', 'reading_progress'],
    version === 2 ? ['folders', 'book_meta', 'vocab_events', 'reading_sessions', 'bookmarks'] : []);
  const platform = top.source_platform;
  if (platform !== 'web' && platform !== 'ios9-native' && platform !== 'ios9-html') {
    return invalid('source_platform', 'unsupported platform');
  }
  const base: NativeSyncV1 = {
    format_version: 1,
    exported_at: utcTimestamp(top.exported_at),
    source_platform: platform,
    vocab: rows(top.vocab, 'vocab', (r, path) => vocabRow(r, path, version), wordKey),
    reading_progress: rows(top.reading_progress, 'reading_progress', progressRow, progressKey)
  };
  if (version === 1) return base;
  const optional = (key: string) => Object.hasOwn(top, key) ? top[key] : [];
  return {
    ...base, format_version: 2,
    folders: rows(optional('folders'), 'folders', folderRow, r => r.folder_id),
    book_meta: rows(optional('book_meta'), 'book_meta', bookMetaRow, r => r.book_id),
    vocab_events: rows(optional('vocab_events'), 'vocab_events', eventRow, r => r.id),
    reading_sessions: rows(optional('reading_sessions'), 'reading_sessions', sessionRow, r => r.id),
    bookmarks: rows(optional('bookmarks'), 'bookmarks', bookmarkRow, r => r.bookmark_id)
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

// Only an explicit legacy export discards v2-only fields; merge never downgrades.
export function convertNativeSync(document: NativeSyncBackup, version: 1): NativeSyncV1;
export function convertNativeSync(document: NativeSyncBackup, version: 2): NativeSyncV2;
export function convertNativeSync(document: NativeSyncBackup, version: 1 | 2): NativeSyncDocument {
  const checked = validateNativeSync(document);
  if (version === 2) return upgrade(checked);
  if (version !== 1) return invalid('format_version', 'unsupported version');
  const { exported_at, source_platform, vocab, reading_progress } = checked;
  return { format_version: 1, exported_at, source_platform,
    vocab: vocab.map(({ lookup_count, ...row }) => row), reading_progress };
}

function upgrade(document: NativeSyncDocument): NativeSyncV2 {
  if (document.format_version === 2) return document;
  return { ...document, format_version: 2, vocab: document.vocab.map(row => ({ ...row, lookup_count: 0 })),
    folders: [], book_meta: [], vocab_events: [], reading_sessions: [], bookmarks: [] };
}

function mergeRows<Table extends string, Row>(
  table: Table, local: Row[], incoming: Row[], keyFor: (row: Row) => string, clock: (row: Row) => number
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
      const newerIncoming = clock(row) > clock(old);
      const reason = newerIncoming ? 'newer-incoming'
        : clock(row) === clock(old) ? 'same-timestamp' : 'newer-local';
      if (newerIncoming) byKey.set(key, row);
      conflicts.push({ table, key, reason, winner: newerIncoming ? 'incoming' : 'local',
        local: { ...old }, incoming: { ...row } });
    }
  }
  return { rows: [...byKey.values()].sort((a, b) => ordinal(keyFor(a), keyFor(b))), conflicts };
}

function mergeHistory<T extends VocabEventRow | ReadingSessionRow>(local: T[], incoming: T[]): T[] {
  // SQLite autoincrement IDs only identify rows *within* a device. Use the
  // canonical payload multiset for replay, not a Set that erases repeated reads.
  const localIds = new Set(local.map(row => row.id));
  const copies = new Map<string, number>();
  const payload = ({ id, ...fields }: T) => JSON.stringify(fields);
  const merged = local.slice();
  let last = 0;
  for (const row of local) {
    last = Math.max(last, row.id);
    const key = payload(row);
    copies.set(key, (copies.get(key) || 0) + 1);
  }
  for (const row of incoming) last = Math.max(last, row.id);
  for (const row of incoming) {
    const key = payload(row);
    const remaining = copies.get(key) || 0;
    if (remaining > 0) {
      copies.set(key, remaining - 1);
      continue;
    }
    const id = localIds.has(row.id) ? historyId(++last, 'history.id') : row.id;
    merged.push({ ...row, id });
  }
  return merged.sort((a, b) => a.id - b.id);
}

function backupOf(local: NativeSyncDocument): NativeSyncBackup {
  // Validation detached the input. Freeze a separate copy, including all
  // extension rows, before normalizing counters or combining history.
  const snapshot = structuredClone(local);
  for (const value of Object.values(snapshot)) {
    if (!Array.isArray(value)) continue;
    for (const row of value) Object.freeze(row);
    Object.freeze(value);
  }
  return Object.freeze(snapshot);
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
  const progress = mergeRows('reading_progress', current.reading_progress, remote.reading_progress,
    progressKey, r => r.updated_at);
  if (current.format_version === 1 && remote.format_version === 1) {
    const vocab = mergeRows('vocab', current.vocab, remote.vocab, wordKey, r => r.updated_at);
    return { merged: { ...current, vocab: vocab.rows, reading_progress: progress.rows }, backup,
      conflicts: [...vocab.conflicts, ...progress.conflicts] };
  }
  const left = upgrade(current), right = upgrade(remote);
  // Counters have no timestamp; take a monotone maximum independently of
  // the winning rating (including imports from old clients with no counter).
  const localWords = new Map(left.vocab.map(row => [row.word_key, row]));
  for (const incoming of right.vocab) {
    const existing = localWords.get(incoming.word_key);
    if (existing) existing.lookup_count = incoming.lookup_count =
      Math.max(existing.lookup_count ?? 0, incoming.lookup_count ?? 0);
  }
  const vocab = mergeRows('vocab', left.vocab, right.vocab, wordKey, r => r.updated_at);
  const folders = mergeRows('folders', left.folders, right.folders, r => r.folder_id, r => r.created_at);
  const meta = mergeRows('book_meta', left.book_meta, right.book_meta, r => r.book_id, r => r.last_opened_at);
  const marks = mergeRows('bookmarks', left.bookmarks, right.bookmarks, r => r.bookmark_id, r => r.created_at);
  return {
    merged: { ...left, vocab: vocab.rows, reading_progress: progress.rows,
      folders: folders.rows, book_meta: meta.rows, bookmarks: marks.rows,
      vocab_events: mergeHistory(left.vocab_events, right.vocab_events),
      reading_sessions: mergeHistory(left.reading_sessions, right.reading_sessions) },
    backup, conflicts: [...vocab.conflicts, ...progress.conflicts, ...folders.conflicts, ...meta.conflicts, ...marks.conflicts]
  };
}

/** Restoring is explicit replacement, not a timestamp merge. */
export function restoreNativeSync(backup: NativeSyncBackup): NativeSyncDocument {
  return validateNativeSync(backup);
}
