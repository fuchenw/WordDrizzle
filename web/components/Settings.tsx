import {Preferences} from './Preferences';
import React, { useEffect, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { applyNativeSyncVocab, db, getUserSettings, updateUserSettings } from '../services/db';
import { formatWordbookYaml, normalizeWordbookFileName, parseWordbookFile } from '../services/wordbook';
import { exportVocabCsv } from '../services/export';
import {
  mergeNativeSync,
  normalizeWordKey,
  parseNativeSync,
  serializeNativeSync,
  validateNativeSync,
  type NativeSyncBackup,
  type NativeSyncConflict,
  type NativeSyncDocument,
  type Rating,
  type VocabRow
} from '../services/nativeSync';
import { normalizePaletteColors } from '../services/settings';
import { AVAILABLE_STARDICTS, DEFAULT_SETTINGS, HIGHLIGHT_PALETTES, KNOWN_HIGHLIGHT_PALETTES } from '../constants';
import { getStarDictStatus, getStarDictStatusMessage } from '../services/stardict';
import Button from './Button';
import { Book, HighlightPalette, UserSettings, VocabWord, WordLevel, WordStatus } from '../types';

const FREQUENCY_LEVEL_LABELS = ['1–3k', '3–6k', '6–10k', '10–20k', '20k+ / unlisted'];
const WORDBOOK_LEVEL_LABELS = ['1', '2', '3', '4', '5', 'w', 'i'];
const SHA256_HEX_RE = /^[0-9a-f]{64}$/;

const isSyncRating = (value: unknown): value is Rating =>
  value === '1' || value === '2' || value === '3' || value === '4' ||
  value === '5' || value === 'w' || value === 'i';

const toSafeTimestamp = (value?: number) =>
  typeof value === 'number' && Number.isFinite(value) && value >= 0
    ? Math.min(Math.floor(value), Number.MAX_SAFE_INTEGER)
    : 0;

const vocabStatusToRating = (entry: VocabWord): Rating => {
  const level = Number(entry.level);
  if (entry.status === WordStatus.Ignored) return 'i';
  if (entry.status === WordStatus.Known) return level === 5 ? '5' : 'w';
  if (level === 1 || level === 2 || level === 3 || level === 4) {
    return String(level) as Rating;
  }
  return '1';
};

const downloadJsonFile = (content: string, fileName: string) => {
  const blob = new Blob([content], { type: 'application/json;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.download = fileName;
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
  URL.revokeObjectURL(url);
};

const buildWebSyncDocument = (
  currentSettings: UserSettings,
  vocabEntries: VocabWord[],
  books: Book[]
): NativeSyncDocument => {
  const titles=new Map(books.map(b=>[b.id,b.title]));
  const bookHashById = new Map<number, string>();
  for (const book of books) {
    if (typeof book.id === 'number' && book.hash) {
      bookHashById.set(book.id, book.hash);
    }
  }

  const vocabMetaByKey = new Map<string, VocabWord>();
  for (const entry of vocabEntries) {
    const key = normalizeWordKey(entry.word);
    if (!key) continue;
    const prev = vocabMetaByKey.get(key);
    if (!prev || entry.addedDate > prev.addedDate) {
      vocabMetaByKey.set(key, entry);
    }
  }

  const buildRow = (wordKey: string, rating: Rating, meta: VocabWord | undefined, fallbackUpdatedAt: number): VocabRow => {
    const rawHash = meta?.sourceHash ?? (typeof meta?.bookId === 'number' ? bookHashById.get(meta.bookId) : undefined);
    const validBookId = rawHash && SHA256_HEX_RE.test(rawHash) ? rawHash : null;
    const context = typeof meta?.contextSentence === 'string' && meta.contextSentence.length > 0
      ? meta.contextSentence
      : null;
    return {
      word_key: wordKey,
      lookup_count: meta?.lookupCount ?? 0,
      book_title: meta?.bookTitle ?? titles.get(meta?.bookId) ?? null,
      rating,
      context_sentence: context,
      book_id: validBookId,
      chapter_index: validBookId ? meta?.chapterIndex ?? 0 : null,
      char_offset: validBookId ? meta?.charOffset ?? 0 : null,
      updated_at: toSafeTimestamp(meta?.updatedAt ?? meta?.addedDate ?? fallbackUpdatedAt)
    };
  };

  const rowsByKey = new Map<string, VocabRow>();
  const settingsStamp = toSafeTimestamp(currentSettings.knownWordsUpdatedAt);

  for (const [rawWord, rawRating] of Object.entries(currentSettings.knownWords || {})) {
    const key = normalizeWordKey(rawWord);
    if (!key || !isSyncRating(rawRating)) continue;
    const candidate = buildRow(key, rawRating, vocabMetaByKey.get(key), settingsStamp);
    const existing = rowsByKey.get(key);
    if (!existing ||
        candidate.updated_at > existing.updated_at ||
        (candidate.updated_at === existing.updated_at && !existing.context_sentence && candidate.context_sentence)) {
      rowsByKey.set(key, candidate);
    }
  }

  for (const [key, meta] of vocabMetaByKey.entries()) {
    if (rowsByKey.has(key)) continue;
    rowsByKey.set(key, buildRow(key, meta.rating ?? vocabStatusToRating(meta), meta, settingsStamp));
  }

  return validateNativeSync({
    format_version: 2,
    exported_at: new Date().toISOString(),
    source_platform: 'web',
    vocab: [...rowsByKey.values()],
    reading_progress: []
  });
};

type PendingSyncImport = {
  fileName: string;
  incomingPlatform: string;
  incomingExportedAt: string;
  incomingVocabCount: number;
  newVocabCount: number;
  mergedVocabCount: number;
  incomingWinsCount: number;
  localWinsCount: number;
  vocabConflictCount: number;
  progressCount: number;
  merged: NativeSyncDocument;
  backup: NativeSyncBackup;
  conflicts: NativeSyncConflict[];
};

const createPaletteId = () =>
  `custom-${Date.now()}-${Math.random().toString(16).slice(2, 8)}`;

const isHexColor = (value: string) => /^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/.test(value);

const getPickerColor = (value: string) => (isHexColor(value) ? value : '#000000');

const normalizePaletteLabel = (value: string, fallback: string) => {
  const next = value.trim();
  return next ? next : fallback;
};

const normalizeShortcutValue = (value: string) => {
  const trimmed = value.trim();
  if (!trimmed) return '';
  return trimmed[0].toLowerCase();
};

const Settings: React.FC = () => {
  const settings = useLiveQuery(getUserSettings, [], DEFAULT_SETTINGS);
  const [dictionaryStatus, setDictionaryStatus] = useState<'idle' | 'indexing' | 'ready' | 'error'>('idle');
  const [dictionaryStatusMessage, setDictionaryStatusMessage] = useState<string | null>(null);
  const [paletteEditor, setPaletteEditor] = useState<{
    kind: 'frequency' | 'wordbook';
    id: string;
    label: string;
    colors: string[];
  } | null>(null);
  const [syncBusy, setSyncBusy] = useState(false);
  const [syncMessage, setSyncMessage] = useState<string | null>(null);
  const [syncError, setSyncError] = useState<string | null>(null);
  const [pendingSyncImport, setPendingSyncImport] = useState<PendingSyncImport | null>(null);
  const [vocabCsvMessage, setVocabCsvMessage] = useState<string | null>(null);

  useEffect(() => {
    const activeId = settings.activeDictionaryId;
    const entry = AVAILABLE_STARDICTS.find((dict) => dict.id === activeId);
    if (!entry) {
      setDictionaryStatus('idle');
      setDictionaryStatusMessage(null);
      return;
    }
    let pollTimer: number | null = null;
    const syncStatus = () => {
      const status = getStarDictStatus(entry.id);
      setDictionaryStatus(status);
      if (status === 'error') {
        setDictionaryStatusMessage(getStarDictStatusMessage(entry.id) || 'Failed to index dictionary');
      } else {
        setDictionaryStatusMessage(null);
      }
      return status;
    };
    const status = syncStatus();
    if (status === 'indexing') {
      pollTimer = window.setInterval(() => {
        const nextStatus = syncStatus();
        if (nextStatus !== 'indexing' && pollTimer) {
          window.clearInterval(pollTimer);
          pollTimer = null;
        }
      }, 500);
    }
    return () => {
      if (pollTimer) {
        window.clearInterval(pollTimer);
      }
    };
  }, [settings.activeDictionaryId]);

  const openPaletteEditor = (kind: 'frequency' | 'wordbook', palette?: HighlightPalette) => {
    const fallbackColors = kind === 'frequency'
      ? DEFAULT_SETTINGS.highlightColors
      : DEFAULT_SETTINGS.knownHighlightColors;
    const currentColors = kind === 'frequency'
      ? settings.highlightColors
      : settings.knownHighlightColors;
    const size = kind === 'frequency' ? 5 : 7;
    const colors = normalizePaletteColors(palette?.colors || currentColors, fallbackColors, size);
    setPaletteEditor({
      kind,
      id: palette?.id || createPaletteId(),
      label: palette?.label || (kind === 'frequency' ? 'Custom Palette' : 'Custom Vocabulary'),
      colors
    });
  };

  const updatePaletteColor = (index: number, value: string) => {
    setPaletteEditor((prev) => {
      if (!prev) return prev;
      const nextColors = [...prev.colors];
      nextColors[index] = value.trim();
      return { ...prev, colors: nextColors };
    });
  };

  const updatePaletteLabel = (value: string) => {
    setPaletteEditor((prev) => (prev ? { ...prev, label: value } : prev));
  };

  const closePaletteEditor = () => {
    setPaletteEditor(null);
  };

  const savePalette = async () => {
    if (!paletteEditor) return;
    const fallbackLabel = paletteEditor.kind === 'frequency' ? 'Custom Palette' : 'Custom Vocabulary';
    const fallbackColors = paletteEditor.kind === 'frequency'
      ? DEFAULT_SETTINGS.highlightColors
      : DEFAULT_SETTINGS.knownHighlightColors;
    const size = paletteEditor.kind === 'frequency' ? 5 : 7;
    const colors = normalizePaletteColors(paletteEditor.colors, fallbackColors, size);
    const label = normalizePaletteLabel(paletteEditor.label, fallbackLabel);
    const nextPalette: HighlightPalette = {
      id: paletteEditor.id,
      label,
      colors
    };
    const updates: Partial<UserSettings> = {};
    if (paletteEditor.kind === 'frequency') {
      const existing = settings.customHighlightPalettes || [];
      const nextCustom = [...existing];
      const index = nextCustom.findIndex((item) => item.id === paletteEditor.id);
      if (index >= 0) {
        nextCustom[index] = nextPalette;
      } else {
        nextCustom.push(nextPalette);
      }
      updates.customHighlightPalettes = nextCustom;
      updates.highlightColors = colors;
    } else {
      const existing = settings.customKnownHighlightPalettes || [];
      const nextCustom = [...existing];
      const index = nextCustom.findIndex((item) => item.id === paletteEditor.id);
      if (index >= 0) {
        nextCustom[index] = nextPalette;
      } else {
        nextCustom.push(nextPalette);
      }
      updates.customKnownHighlightPalettes = nextCustom;
      updates.knownHighlightColors = colors;
    }
    await updateUserSettings(updates);
    setPaletteEditor(null);
  };

  const handleSettingChange = async (updates: Partial<UserSettings>) => {
    await updateUserSettings(updates);
  };

  const handleImportKnownWords = async (event: React.ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    if (!file) return;
    try {
      const raw = await file.text();
      const parsed = parseWordbookFile(raw, file.name);
      await updateUserSettings({
        knownWords: parsed,
        knownWordsFileName: file.name
      });
    } catch (error) {
      console.error('Failed to import vocabulary ratings', error);
      alert('No changes saved. Check the vocabulary ratings format and entries.');
    } finally {
      event.target.value = '';
    }
  };

  const handleExportKnownWords = async () => {
    const fileName = normalizeWordbookFileName(settings.knownWordsFileName);
    const payload = formatWordbookYaml(settings.knownWords || {});
    const blob = new Blob([payload], { type: 'text/yaml' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = fileName;
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    URL.revokeObjectURL(url);
    if (fileName !== settings.knownWordsFileName) {
      await updateUserSettings({ knownWordsFileName: fileName });
    }
  };

  const handleExportVocabCsv = async () => {
    const [vocabEntries, books] = await Promise.all([db.vocab.toArray(), db.books.toArray()]);
    if (!vocabEntries.length) {
      setVocabCsvMessage('No vocabulary entries to export.');
      return;
    }
    const titles = new Map(books.map((book) => [book.id, book.title]));
    exportVocabCsv(
      vocabEntries.map((word) => ({ ...word, bookTitle: word.bookTitle || titles.get(word.bookId) })),
      'WordDrizzle.csv'
    );
    await updateUserSettings({ lastCsvExportAt: Date.now() });
    setVocabCsvMessage(`${vocabEntries.length} rows exported.`);
  };

  const openWordbookPreview = () => {
    const fileName = normalizeWordbookFileName(settings.knownWordsFileName);
    const payload = formatWordbookYaml(settings.knownWords || {});
    const preview = window.open('', '_blank');
    if (!preview) {
      alert('Popup blocked. Please allow popups to view the vocabulary ratings.');
      return;
    }
    preview.document.title = fileName;
    const title = preview.document.createElement('h1');
    title.textContent = fileName;
    const pre = preview.document.createElement('pre');
    pre.textContent = payload;
    preview.document.body.append(title, pre);
  };

  const buildCurrentWebSyncDoc = async () => {
    const [currentSettings, vocabEntries, books] = await Promise.all([
      getUserSettings(),
      db.vocab.toArray(),
      db.books.toArray()
    ]);
    return validateNativeSync({...buildWebSyncDocument(currentSettings, vocabEntries, books),
      vocab_events:await db.vocabEvents.toArray(),reading_sessions:await db.readingSessions.toArray()});
  };

  const handleExportSyncJson = async () => {
    setSyncError(null);
    setSyncMessage(null);
    setSyncBusy(true);
    try {
      const doc = await buildCurrentWebSyncDoc();
      const payload = serializeNativeSync(doc);
      const dateStamp = new Date().toISOString().slice(0, 10);
      const fileName = `worddrizzle-web-sync-${dateStamp}.json`;
      downloadJsonFile(payload, fileName);
      setSyncMessage(`Exported ${doc.vocab.length} vocab entries to ${fileName}.`);
    } catch (error) {
      console.error('Failed to export JSON v2 sync file', error);
      setSyncError(error instanceof Error ? error.message : 'Failed to export JSON v2 sync file.');
    } finally {
      setSyncBusy(false);
    }
  };

  const handleSelectSyncImport = async (event: React.ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    if (!file) return;
    setSyncError(null);
    setSyncMessage(null);
    setPendingSyncImport(null);
    setSyncBusy(true);
    try {
      const raw = await file.text();
      const incoming = parseNativeSync(raw);
      const local = await buildCurrentWebSyncDoc();
      const { merged, backup, conflicts } = mergeNativeSync(local, incoming);
      const localKeys = new Set(local.vocab.map((row) => row.word_key));
      const newVocabCount = incoming.vocab.filter((row) => !localKeys.has(row.word_key)).length;
      const vocabConflicts = conflicts.filter((item) => item.table === 'vocab');
      const incomingWinsCount = vocabConflicts.filter((item) => item.winner === 'incoming').length;
      const localWinsCount = vocabConflicts.length - incomingWinsCount;
      setPendingSyncImport({
        fileName: file.name,
        incomingPlatform: incoming.source_platform,
        incomingExportedAt: incoming.exported_at,
        incomingVocabCount: incoming.vocab.length,
        newVocabCount,
        mergedVocabCount: merged.vocab.length,
        incomingWinsCount,
        localWinsCount,
        vocabConflictCount: vocabConflicts.length,
        progressCount: merged.reading_progress.length,
        merged,
        backup,
        conflicts: vocabConflicts
      });
    } catch (error) {
      console.error('Failed to parse JSON v2 sync file', error);
      setSyncError(error instanceof Error ? error.message : 'Invalid JSON v2 sync file. No changes applied.');
    } finally {
      event.target.value = '';
      setSyncBusy(false);
    }
  };

  const handleConfirmSyncImport = async () => {
    if (!pendingSyncImport) return;
    setSyncError(null);
    setSyncBusy(true);
    try {
      const dateStamp = new Date().toISOString().slice(0, 10);
      const backupFileName = `worddrizzle-web-backup-${dateStamp}.json`;
      downloadJsonFile(serializeNativeSync(pendingSyncImport.backup), backupFileName);
      await applyNativeSyncVocab(pendingSyncImport.merged.vocab,pendingSyncImport.merged.vocab_events,pendingSyncImport.merged.reading_sessions);
      setSyncMessage(
        `Merged ${pendingSyncImport.incomingVocabCount} incoming entries (${pendingSyncImport.newVocabCount} new, ${pendingSyncImport.vocabConflictCount} conflicts). Backup saved to ${backupFileName}.`
      );
      setPendingSyncImport(null);
    } catch (error) {
      console.error('Failed to apply JSON v2 sync import', error);
      setSyncError(error instanceof Error ? error.message : 'Failed to apply sync merge.');
    } finally {
      setSyncBusy(false);
    }
  };

  const handleCancelSyncImport = () => {
    setPendingSyncImport(null);
    setSyncError(null);
  };

  const levelOptions = [
    { value: -1, label: 'Show all' },
    { value: WordLevel.Foundational, label: '3k+' },
    { value: WordLevel.Intermediate, label: '6k+' },
    { value: WordLevel.Advanced, label: '10k+' },
    { value: WordLevel.Expert, label: '20k+ / unlisted' },
    ...(settings.userLevel === WordLevel.Rare ? [{ value: WordLevel.Rare, label: 'Hide all (legacy)' }] : [])
  ];

  const highlightPalettes: HighlightPalette[] = [
    ...HIGHLIGHT_PALETTES,
    ...(settings.customHighlightPalettes || [])
  ];
  const knownHighlightPalettes: HighlightPalette[] = [
    ...KNOWN_HIGHLIGHT_PALETTES,
    ...(settings.customKnownHighlightPalettes || [])
  ];
  const customHighlightIds = new Set((settings.customHighlightPalettes || []).map((palette) => palette.id));
  const customKnownHighlightIds = new Set((settings.customKnownHighlightPalettes || []).map((palette) => palette.id));

  const renderPaletteEditor = (kind: 'frequency' | 'wordbook') => {
    if (!paletteEditor || paletteEditor.kind !== kind) return null;
    const labels = kind === 'frequency' ? FREQUENCY_LEVEL_LABELS : WORDBOOK_LEVEL_LABELS;
    const placeholder = kind === 'wordbook' ? '#rrggbb or transparent' : '#rrggbb';
    return (
      <div className="mt-4 border border-gray-200 rounded-lg p-4 bg-gray-50">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <label className="text-sm font-medium text-gray-700">
            Palette name
            <input
              className="mt-2 w-full border border-gray-300 rounded-md px-3 py-2 text-sm"
              value={paletteEditor.label}
              onChange={(e) => updatePaletteLabel(e.target.value)}
              placeholder="Palette name"
            />
          </label>
          <div className="flex items-center gap-2">
            <Button size="sm" onClick={savePalette}>
              Save
            </Button>
            <Button size="sm" variant="secondary" onClick={closePaletteEditor}>
              Cancel
            </Button>
          </div>
        </div>
        <div className="mt-4 grid gap-3">
          {labels.map((label, index) => (
            <div key={`${kind}-${label}`} className="flex items-center gap-3">
              <div className="w-6 text-xs font-semibold text-gray-600">{label}</div>
              <input
                type="color"
                value={getPickerColor(paletteEditor.colors[index] || '')}
                onChange={(e) => updatePaletteColor(index, e.target.value)}
                className="h-9 w-12 border border-gray-300 rounded"
              />
              <input
                type="text"
                value={paletteEditor.colors[index] || ''}
                onChange={(e) => updatePaletteColor(index, e.target.value)}
                placeholder={placeholder}
                className="flex-1 border border-gray-300 rounded-md px-3 py-2 text-sm"
              />
            </div>
          ))}
        </div>
        {kind === 'wordbook' && (
          <p className="mt-3 text-xs text-gray-500">
            Set w/i to transparent for hidden highlights.
          </p>
        )}
      </div>
    );
  };

  const knownWordCount = Object.keys(settings.knownWords || {}).length;

  return (
    <div className="max-w-3xl mx-auto p-6">
      <h1 className="text-2xl font-bold mb-6">Settings & Data</h1>

      <div className="bg-white rounded-lg shadow-sm border border-gray-200 p-6 mb-6">
        <h2 className="text-lg font-semibold mb-4">Reading Preferences</h2><Preferences settings={settings}/>
        <div className="grid gap-4 sm:grid-cols-2">
          <label className="text-sm font-medium text-gray-700">
            Frequency threshold
            <select
              className="mt-2 w-full border border-gray-300 rounded-md px-3 py-2 text-sm"
              value={settings.userLevel}
              onChange={(e) => handleSettingChange({ userLevel: Number(e.target.value) as UserSettings['userLevel'] })}
            >
              {levelOptions.map((option) => (
                <option key={option.value} value={option.value}>
                  {option.label}
                </option>
              ))}
            </select>
          </label>
          <div className="flex flex-col gap-3 text-sm text-gray-700">
            <label className="flex items-center gap-2">
              <input
                type="checkbox"
                checked={settings.showRuby}
                onChange={(e) => handleSettingChange({ showRuby: e.target.checked })}
              />
              Show inline translations
            </label>
            <label className="flex items-center gap-2">
              <input
                type="checkbox"
                checked={settings.showHighlights}
                onChange={(e) => handleSettingChange({ showHighlights: e.target.checked })}
              />
              Show frequency highlights
            </label>
            <label className="flex items-center gap-2">
              <input
                type="checkbox"
                checked={settings.showKnownHighlights}
                onChange={(e) => handleSettingChange({ showKnownHighlights: e.target.checked })}
              />
              Show vocabulary highlights
            </label>
          </div>
        </div>
        <div className="mt-4 grid gap-4 sm:grid-cols-2">
          <label className="text-sm font-medium text-gray-700">
            Translation size
            <div className="mt-2 flex items-center gap-3">
              <input
                type="range"
                min="0.45"
                max="0.9"
                step="0.05"
                value={settings.translationFontSize}
                onChange={(e) => handleSettingChange({ translationFontSize: Number(e.target.value) })}
                className="w-full"
              />
              <span className="text-xs text-gray-500 w-12 text-right">
                {settings.translationFontSize.toFixed(2)}em
              </span>
            </div>
          </label>
          <label className="text-sm font-medium text-gray-700">
            Translation color
            <div className="mt-2 flex items-center gap-3">
              <input
                type="color"
                value={settings.translationColor}
                onChange={(e) => handleSettingChange({ translationColor: e.target.value })}
                className="h-10 w-16 border border-gray-300 rounded"
              />
              <span className="text-xs text-gray-500">{settings.translationColor}</span>
            </div>
          </label>
        </div>
        <div className="mt-4">
          <div className="text-sm font-medium text-gray-700 mb-2">Frequency highlight palette</div>
          <div className="flex flex-wrap gap-2 items-center">
            {highlightPalettes.map((palette) => {
              const isCustom = customHighlightIds.has(palette.id);
              return (
                <div key={palette.id} className="flex items-center gap-2">
                  <button
                    onClick={() => handleSettingChange({ highlightColors: [...palette.colors] })}
                    className="px-3 py-2 text-xs border border-gray-300 rounded-md hover:bg-gray-50"
                    type="button"
                  >
                    <div className="flex items-center gap-2">
                      <span>{palette.label}</span>
                      <span className="flex gap-1">
                        {palette.colors.map((color, index) => (
                          <span
                            key={`${palette.id}-${color}-${index}`}
                            className="h-3 w-3 rounded-full border border-gray-200"
                            style={{ backgroundColor: color }}
                          ></span>
                        ))}
                      </span>
                    </div>
                  </button>
                  {isCustom && (
                    <button
                      type="button"
                      onClick={() => openPaletteEditor('frequency', palette)}
                      className="text-[10px] uppercase tracking-wide text-gray-500 hover:text-gray-700"
                    >
                      Edit
                    </button>
                  )}
                </div>
              );
            })}
            <button
              type="button"
              onClick={() => openPaletteEditor('frequency')}
              className="px-3 py-2 text-xs border border-dashed border-gray-300 rounded-md text-gray-600 hover:bg-gray-50"
            >
              + Add
            </button>
          </div>
          {renderPaletteEditor('frequency')}
        </div>
        <div className="mt-4">
          <div className="text-sm font-medium text-gray-700 mb-2">Shortcuts</div>
          <div className="grid gap-3 sm:grid-cols-3">
            <label className="text-xs font-medium text-gray-600">
              Translations
              <input
                type="text"
                maxLength={1}
                value={(settings.shortcutShowRuby || '').toUpperCase()}
                onChange={(e) => handleSettingChange({ shortcutShowRuby: normalizeShortcutValue(e.target.value) })}
                className="mt-2 w-full border border-gray-300 rounded-md px-3 py-2 text-sm uppercase"
              />
            </label>
            <label className="text-xs font-medium text-gray-600">
              Frequency
              <input
                type="text"
                maxLength={1}
                value={(settings.shortcutShowHighlights || '').toUpperCase()}
                onChange={(e) => handleSettingChange({ shortcutShowHighlights: normalizeShortcutValue(e.target.value) })}
                className="mt-2 w-full border border-gray-300 rounded-md px-3 py-2 text-sm uppercase"
              />
            </label>
            <label className="text-xs font-medium text-gray-600">
              Vocabulary
              <input
                type="text"
                maxLength={1}
                value={(settings.shortcutShowKnownHighlights || '').toUpperCase()}
                onChange={(e) => handleSettingChange({ shortcutShowKnownHighlights: normalizeShortcutValue(e.target.value) })}
                className="mt-2 w-full border border-gray-300 rounded-md px-3 py-2 text-sm uppercase"
              />
            </label>
          </div>
          <p className="text-xs text-gray-400 mt-2">
            Single letter; leave empty to disable. Avoid 1-5, w, i.
          </p>
        </div>
      </div>

      <div className="bg-white rounded-lg shadow-sm border border-gray-200 p-6 mb-6">
        <h2 className="text-lg font-semibold mb-4">Vocabulary</h2>
        <div className="text-sm text-gray-600 mb-4">
          <div>
            Ratings file:{' '}
            <button
              type="button"
              onClick={openWordbookPreview}
              className="font-medium text-blue-600 hover:text-blue-700 underline"
            >
              {normalizeWordbookFileName(settings.knownWordsFileName)}
            </button>
          </div>
          <div>Entries: <span className="font-medium text-gray-900">{knownWordCount}</span></div>
        </div>
        <div className="flex flex-wrap gap-3 items-center">
          <label className="px-3 py-2 text-xs border border-gray-300 rounded-md hover:bg-gray-50 cursor-pointer">
            Import Ratings (YAML)
            <input
              type="file"
              accept=".yaml,.yml,.json,application/json,text/yaml,application/x-yaml"
              onChange={handleImportKnownWords}
              className="hidden"
            />
          </label>
          <Button variant="secondary" onClick={handleExportKnownWords}>
            Export Ratings (YAML)
          </Button>
          <Button variant="secondary" onClick={handleExportVocabCsv}>
            Export Vocabulary (CSV)
          </Button>
        </div>
        {vocabCsvMessage && (
          <div className="mt-3 text-xs text-gray-600" role="status">
            {vocabCsvMessage}
          </div>
        )}
        <p className="text-xs text-gray-400 mt-3">
          Use keys 1-5, w, i when hovering a word to update ratings. YAML stores word ratings; CSV exports definitions, examples, and sources.
        </p>
        <div className="mt-4">
          <div className="text-sm font-medium text-gray-700 mb-2">Vocabulary highlight palette</div>
          <div className="flex flex-wrap gap-2 items-center">
            {knownHighlightPalettes.map((palette) => {
              const isCustom = customKnownHighlightIds.has(palette.id);
              return (
                <div key={palette.id} className="flex items-center gap-2">
                  <button
                    onClick={() => handleSettingChange({ knownHighlightColors: [...palette.colors] })}
                    className="px-3 py-2 text-xs border border-gray-300 rounded-md hover:bg-gray-50"
                    type="button"
                  >
                    <div className="flex items-center gap-2">
                      <span>{palette.label}</span>
                      <span className="flex gap-1">
                        {palette.colors.map((color, index) => (
                          <span
                            key={`${palette.id}-${color}-${index}`}
                            className="h-3 w-3 rounded-full border border-gray-200"
                            style={{ backgroundColor: color }}
                          ></span>
                        ))}
                      </span>
                    </div>
                  </button>
                  {isCustom && (
                    <button
                      type="button"
                      onClick={() => openPaletteEditor('wordbook', palette)}
                      className="text-[10px] uppercase tracking-wide text-gray-500 hover:text-gray-700"
                    >
                      Edit
                    </button>
                  )}
                </div>
              );
            })}
            <button
              type="button"
              onClick={() => openPaletteEditor('wordbook')}
              className="px-3 py-2 text-xs border border-dashed border-gray-300 rounded-md text-gray-600 hover:bg-gray-50"
            >
              + Add
            </button>
          </div>
          {renderPaletteEditor('wordbook')}
        </div>
      </div>

      <div className="bg-white rounded-lg shadow-sm border border-gray-200 p-6 mb-6">
        <h2 className="text-lg font-semibold mb-2">Learning Records</h2>
        <p className="text-xs text-gray-500 mb-4">
          Sync and back up vocabulary data, learning history, and reading time between PC Web and iPad using strict WordDrizzle JSON v2 files. Legacy v1 files are rejected without modifying local data.
        </p>
        <div className="flex flex-wrap gap-3 items-center">
          <Button variant="secondary" disabled={syncBusy} onClick={handleExportSyncJson}>
            Export Learning Records (JSON)
          </Button>
          <label className={`px-3 py-2 text-xs border border-gray-300 rounded-md hover:bg-gray-50 cursor-pointer ${syncBusy ? 'opacity-50 pointer-events-none' : ''}`}>
            Merge Learning Records (JSON)
            <input
              type="file"
              accept=".json,application/json"
              disabled={syncBusy}
              onChange={handleSelectSyncImport}
              className="hidden"
            />
          </label>
        </div>
        {syncError && (
          <div className="mt-3 rounded-md border border-red-200 bg-red-50 px-3 py-2 text-xs text-red-700" role="alert">
            {syncError}
          </div>
        )}
        {syncMessage && (
          <div className="mt-3 rounded-md border border-green-200 bg-green-50 px-3 py-2 text-xs text-green-700" role="status">
            {syncMessage}
          </div>
        )}
        {pendingSyncImport && (
          <div className="mt-4 rounded-lg border border-blue-200 bg-blue-50 p-4 text-xs text-gray-700">
            <div className="font-semibold text-gray-900 mb-2">
              Preview Merge: {pendingSyncImport.fileName}
            </div>
            <div className="grid gap-1 sm:grid-cols-2 mb-3">
              <div>Source: <span className="font-medium">{pendingSyncImport.incomingPlatform}</span></div>
              <div>Exported: <span className="font-medium">{pendingSyncImport.incomingExportedAt}</span></div>
              <div>Incoming vocab: <span className="font-medium">{pendingSyncImport.incomingVocabCount}</span></div>
              <div>New entries: <span className="font-medium">{pendingSyncImport.newVocabCount}</span></div>
              <div>Total after merge: <span className="font-medium">{pendingSyncImport.mergedVocabCount}</span></div>
              <div>
                Conflicts: <span className="font-medium">{pendingSyncImport.vocabConflictCount}</span>
                {pendingSyncImport.vocabConflictCount > 0 && (
                  <span> ({pendingSyncImport.incomingWinsCount} incoming wins, {pendingSyncImport.localWinsCount} local wins)</span>
                )}
              </div>
              <div>Reading progress records: <span className="font-medium">{pendingSyncImport.progressCount}</span></div>
            </div>
            {pendingSyncImport.conflicts.length > 0 && (
              <div className="mb-3 rounded border border-blue-100 bg-white p-2 max-h-28 overflow-y-auto">
                <div className="text-[11px] font-medium text-gray-600 mb-1">
                  Sample conflicts ({Math.min(5, pendingSyncImport.conflicts.length)} of {pendingSyncImport.conflicts.length})
                </div>
                {pendingSyncImport.conflicts.slice(0, 5).map((conflict) => {
                  const localRating = conflict.table === 'vocab' ? conflict.local.rating : '';
                  const incomingRating = conflict.table === 'vocab' ? conflict.incoming.rating : '';
                  return (
                    <div key={`${conflict.table}-${conflict.key}`} className="text-[11px] text-gray-600">
                      <span className="font-medium text-gray-800">{conflict.key}</span>: {localRating} → {incomingRating} ({conflict.winner} wins, {conflict.reason})
                    </div>
                  );
                })}
              </div>
            )}
            <p className="text-[11px] text-gray-600 mb-3">
              Confirming will automatically download a read-only local backup snapshot before applying the merge.
            </p>
            <div className="flex items-center gap-2">
              <Button size="sm" disabled={syncBusy} onClick={handleConfirmSyncImport}>
                Confirm &amp; Merge
              </Button>
              <Button size="sm" variant="secondary" disabled={syncBusy} onClick={handleCancelSyncImport}>
                Cancel
              </Button>
            </div>
          </div>
        )}
      </div>

      <div className="bg-white rounded-lg shadow-sm border border-gray-200 p-6 mb-6">
        <h2 className="text-lg font-semibold mb-4">Dictionary</h2>
        <label className="text-sm font-medium text-gray-700 block">
          Active dictionary folder
          <select
            className="mt-2 w-full border border-gray-300 rounded-md px-3 py-2 text-sm"
            value={settings.activeDictionaryId || ''}
            onChange={(e) => handleSettingChange({ activeDictionaryId: e.target.value })}
          >
            {AVAILABLE_STARDICTS.map((dict) => (
              <option key={dict.id} value={dict.id}>
                {dict.folder}
              </option>
            ))}
          </select>
        </label>
        <div className="mt-3 text-xs text-gray-500">
          {dictionaryStatus === 'indexing' && 'Indexing dictionary...'}
          {dictionaryStatus === 'ready' && 'Dictionary index ready.'}
          {dictionaryStatus === 'error' && (dictionaryStatusMessage || 'Dictionary error.')}
          {dictionaryStatus === 'idle' && 'Optional. Loads on first lookup. Reload after adding local files.'}
        </div>
        <div className="mt-2 text-xs text-gray-400">
          Frequency table: built-in COCA 20,000 word list.
        </div>
      </div>


    </div>
  );
};

export default Settings;
