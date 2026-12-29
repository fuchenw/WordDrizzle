import { DEFAULT_SETTINGS } from '../constants';
import { UserSettingsRecord } from '../types';

export const SETTINGS_ID = 'default';

const normalizeShortcut = (value: unknown, fallback: string) => {
  if (typeof value !== 'string') return fallback;
  const trimmed = value.trim();
  if (!trimmed) return fallback;
  return trimmed[0].toLowerCase();
};

export const normalizePaletteColors = (colors: string[] | undefined, fallback: string[], size: number) => {
  const next = Array.isArray(colors) ? [...colors] : [];
  while (next.length < size) {
    next.push(fallback[next.length] || fallback[fallback.length - 1]);
  }
  return next.slice(0, size);
};

export const normalizeSettings = (record?: Partial<UserSettingsRecord>): UserSettingsRecord => {
  const merged = { ...DEFAULT_SETTINGS, ...record, id: SETTINGS_ID };
  if (!['white','paper','night'].includes(merged.readerTheme)) merged.readerTheme = 'white';
  if (![0,1,2].includes(merged.glossHideMode)) merged.glossHideMode = 1;
  merged.lookupFontSize = Math.min(24, Math.max(12, Number(merged.lookupFontSize) || 16));
  merged.speechRate = Math.min(1.3, Math.max(.7, Number(merged.speechRate) || 1));
  if (merged.speechAccent !== 'en-GB') merged.speechAccent = 'en-US';
  const words = merged.knownWords;
  merged.knownWords = words && typeof words === 'object' && !Array.isArray(words) ? { ...words } : {};
  if (!Number.isFinite(merged.knownWordsUpdatedAt)) merged.knownWordsUpdatedAt = 0;
  merged.highlightColors = normalizePaletteColors(merged.highlightColors, DEFAULT_SETTINGS.highlightColors, 5);
  merged.knownHighlightColors = normalizePaletteColors(merged.knownHighlightColors, DEFAULT_SETTINGS.knownHighlightColors, 7);
  for (const field of ['customHighlightPalettes', 'customKnownHighlightPalettes'] as const) {
    if (!Array.isArray(merged[field])) merged[field] = [];
  }
  for (const key of ['shortcutShowRuby', 'shortcutShowHighlights', 'shortcutShowKnownHighlights'] as const) {
    merged[key] = normalizeShortcut(merged[key], DEFAULT_SETTINGS[key]);
  }
  merged.activeDictionaryId ||= DEFAULT_SETTINGS.activeDictionaryId;
  return merged;
};
