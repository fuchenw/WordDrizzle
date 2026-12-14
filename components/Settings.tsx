import React, { useEffect, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { getUserSettings, updateUserSettings } from '../services/db';
import { formatWordbookYaml, normalizeWordbookFileName, parseWordbookFile } from '../services/wordbook';
import { normalizePaletteColors } from '../services/settings';
import { AVAILABLE_STARDICTS, DEFAULT_SETTINGS, HIGHLIGHT_PALETTES, KNOWN_HIGHLIGHT_PALETTES } from '../constants';
import { getStarDictStatus, getStarDictStatusMessage } from '../services/stardict';
import Button from './Button';
import { HighlightPalette, UserSettings, WordLevel } from '../types';

const FREQUENCY_LEVEL_LABELS = ['1', '2', '3', '4', '5'];
const WORDBOOK_LEVEL_LABELS = ['1', '2', '3', '4', '5', 'w', 'i'];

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
      label: palette?.label || (kind === 'frequency' ? 'Custom Palette' : 'Custom Wordbook'),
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
    const fallbackLabel = paletteEditor.kind === 'frequency' ? 'Custom Palette' : 'Custom Wordbook';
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
      console.error('Failed to import wordbook', error);
      alert('No changes saved. Check the wordbook format and entries.');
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

  const openWordbookPreview = () => {
    const fileName = normalizeWordbookFileName(settings.knownWordsFileName);
    const payload = formatWordbookYaml(settings.knownWords || {});
    const preview = window.open('', '_blank');
    if (!preview) {
      alert('Popup blocked. Please allow popups to view the wordbook.');
      return;
    }
    preview.document.title = fileName;
    const title = preview.document.createElement('h1');
    title.textContent = fileName;
    const pre = preview.document.createElement('pre');
    pre.textContent = payload;
    preview.document.body.append(title, pre);
  };

  const levelOptions = [
    { value: WordLevel.Foundational, label: 'Foundational (0-2k)' },
    { value: WordLevel.Intermediate, label: 'Intermediate (2-5k)' },
    { value: WordLevel.Advanced, label: 'Advanced (5-9k)' },
    { value: WordLevel.Expert, label: 'Expert (9-15k)' },
    { value: WordLevel.Rare, label: 'Rare (15k+)' }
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
        <h2 className="text-lg font-semibold mb-4">Reading Preferences</h2>
        <div className="grid gap-4 sm:grid-cols-2">
          <label className="text-sm font-medium text-gray-700">
            Word Level
            <select
              className="mt-2 w-full border border-gray-300 rounded-md px-3 py-2 text-sm"
              value={settings.userLevel}
              onChange={(e) => handleSettingChange({ userLevel: Number(e.target.value) as WordLevel })}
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
              Show wordbook highlights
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
              Wordbook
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
        <h2 className="text-lg font-semibold mb-4">Wordbook</h2>
        <div className="text-sm text-gray-600 mb-4">
          <div>
            Current file:{' '}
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
            Import YAML/JSON
            <input
              type="file"
              accept=".yaml,.yml,.json,application/json,text/yaml,application/x-yaml"
              onChange={handleImportKnownWords}
              className="hidden"
            />
          </label>
          <Button variant="secondary" onClick={handleExportKnownWords}>
            Export YAML
          </Button>
        </div>
        <p className="text-xs text-gray-400 mt-3">
          Use keys 1-5, w, i when hovering a word to update this wordbook. YAML supports # comments.
        </p>
        <div className="mt-4">
          <div className="text-sm font-medium text-gray-700 mb-2">Wordbook highlight palette</div>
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
      </div>


    </div>
  );
};

export default Settings;
