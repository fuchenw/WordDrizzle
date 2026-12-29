import {Preferences} from './Preferences';
import React, { useEffect, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db, getUserSettings, readLearningVocab, updateUserSettings } from '../services/db';
import { formatWordbookYaml, normalizeWordbookFileName, parseWordbookFile } from '../services/wordbook';
import { exportVocabCsv } from '../services/export';
import { exportLearningJson, previewLearningImport, commitLearningImport, listLearningBackups,
  restoreLearningBackup, type ImportPreview } from '../services/learningExchange';
import { LIMIT } from '../services/learningWire.mjs';
import { normalizePaletteColors } from '../services/settings';
import { AVAILABLE_STARDICTS, DEFAULT_SETTINGS, HIGHLIGHT_PALETTES, KNOWN_HIGHLIGHT_PALETTES } from '../constants';
import { getStarDictStatus, getStarDictStatusMessage } from '../services/stardict';
import Button from './Button';
import { HighlightPalette, UserSettings, WordLevel } from '../types';

const FREQUENCY_LEVEL_LABELS = ['1–3k', '3–6k', '6–10k', '10–20k', '20k+ / unlisted'];
const WORDBOOK_LEVEL_LABELS = ['1', '2', '3', '4', '5', 'w', 'i'];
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

type PendingSyncImport = ImportPreview & {fileName:string};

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
  const backups=useLiveQuery(()=>listLearningBackups(),[],[]);
  const [restoreId,setRestoreId]=useState('');
  const [confirmRestore,setConfirmRestore]=useState(false);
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
    const [vocabEntries, books] = await Promise.all([readLearningVocab(), db.books.toArray()]);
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

  const syncFailure = (error:unknown) => error instanceof Error && /quota/i.test(error.name+' '+error.message)
    ? 'Storage is full. No changes saved. Free space outside your WordDrizzle data or use another browser profile; existing records and backups were not deleted.'
    : error instanceof Error ? error.message + ' No changes saved.' : 'Learning exchange failed. No changes saved.';

  const handleExportSyncJson = async () => {
    setSyncError(null);setSyncMessage(null);setSyncBusy(true);
    try {
      const payload=await exportLearningJson();
      downloadJsonFile(payload,`worddrizzle-learning-v3-${new Date().toISOString().slice(0,10)}.json`);
      setSyncMessage('Exported V3 learning records. This exchange does not include local books, positions or device preferences.');
    }catch(error){setSyncError(syncFailure(error));}finally{setSyncBusy(false);}
  };

  const handleSelectSyncImport = async (event:React.ChangeEvent<HTMLInputElement>) => {
    const file=event.target.files?.[0];if(!file)return;
    setSyncError(null);setSyncMessage(null);setPendingSyncImport(null);setSyncBusy(true);setConfirmRestore(false);
    try{
      if(file.size>LIMIT)throw new Error('JSON exceeds 16 MiB');
      const plan=await previewLearningImport(await file.arrayBuffer());
      setPendingSyncImport({...plan,fileName:file.name});
    }catch(error){setSyncError(syncFailure(error));}
    finally{event.target.value='';setSyncBusy(false);}
  };
  const handleConfirmSyncImport=async()=>{
    if(!pendingSyncImport)return;
    setSyncError(null);setSyncBusy(true);
    try{
      const result=await commitLearningImport(pendingSyncImport);
      setSyncMessage(result.backupId
        ? 'Merged V3 learning records. Verified full local backup saved in this browser.'
        : 'No changes needed; these learning records are already merged.');
      setPendingSyncImport(null);
    }catch(error){setSyncError(syncFailure(error));setPendingSyncImport(null);}
    finally{setSyncBusy(false);}
  };
  const handleCancelSyncImport=()=>{
    setPendingSyncImport(null);setSyncError(null);setSyncMessage(null);
  };
  const handleRestoreBackup=async()=>{
    if(!restoreId||!confirmRestore)return;
    setSyncBusy(true);setSyncError(null);setSyncMessage(null);
    try{
      await restoreLearningBackup(restoreId);
      setSyncMessage('Restored the full local backup. A verified undo backup was also retained.');
      setRestoreId('');
    }catch(error){setSyncError(syncFailure(error));}
    finally{setConfirmRestore(false);setSyncBusy(false);}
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
              accept=".yaml,.yml,text/yaml,application/x-yaml"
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
          Exchange vocabulary, independent sentences and learning history using strict WordDrizzle JSON V3 only. V1/V2 and other JSON are refused without modifying local data. This is not a full-device backup.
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
              <div>New rows: <b>{pendingSyncImport.totals.added}</b></div>
              <div>Updated rows: <b>{pendingSyncImport.totals.updated}</b></div>
              <div>Skipped rows: <b>{pendingSyncImport.totals.skipped}</b></div>
              <div>Resolved conflicts: <b>{pendingSyncImport.totals.conflicts}</b></div>
              <div>Removed by sentence deletion: <b>{pendingSyncImport.totals.removed}</b></div>
            </div>
            <details className="mb-3"><summary>Per-table preview</summary>
              <table className="w-full text-left">
                <thead><tr><th>Table</th><th>New</th><th>Updated</th><th>Skipped</th><th>Conflicts</th><th>Removed</th></tr></thead>
                <tbody>{Object.entries(pendingSyncImport.counts).map(([name,c])=>
                  <tr key={name}><td>{name}</td><td>{c.added}</td><td>{c.updated}</td><td>{c.skipped}</td><td>{c.conflicts}</td><td>{c.removed}</td></tr>
                )}</tbody>
              </table>
            </details>
            <p className="text-[11px] text-gray-600 mb-3">
              Confirming writes a verified full local backup (including books and preferences) before the atomic merge. A hard identity collision is rejected outright.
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
        <details className="mt-4 text-sm">
          <summary>Local full backups ({backups.length})</summary>
          <p className="text-xs text-gray-600 mt-2">Backups stay in this browser. They are not JSON exchange files and include local books, reading positions and device preferences. Keep a separate device backup before clearing browser data.</p>
          {!!backups.length&&<div className="mt-2">
            <label>Select local backup
              <select className="block w-full border p-2" aria-label="Select local backup" value={restoreId} disabled={syncBusy||!!pendingSyncImport} onChange={e=>{setRestoreId(e.target.value);setConfirmRestore(false);}}>
                <option value="">Choose a backup</option>
                {backups.map(b=><option value={b.id} key={b.id}>{new Date(b.createdAt).toLocaleString()} · before {b.reason} · {b.id.slice(0,8)}</option>)}
              </select>
            </label>
            <Button variant="secondary" disabled={!restoreId||syncBusy||!!pendingSyncImport} onClick={()=>setConfirmRestore(true)}>Restore local backup</Button>
            {confirmRestore&&<div className="mt-2 border rounded p-3">
              <p>This replaces the current local library, learning records and preferences with that backup. An undo backup of the current state will be saved first.</p>
              <Button disabled={syncBusy} onClick={handleRestoreBackup}>Confirm full restore</Button>
              <Button variant="secondary" disabled={syncBusy} onClick={()=>setConfirmRestore(false)}>Cancel restore</Button>
            </div>}
          </div>}
        </details>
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
