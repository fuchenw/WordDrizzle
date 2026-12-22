import { WordLevel, UserSettings, HighlightPalette } from './types';

export const DEFAULT_SETTINGS: UserSettings = {
  readerTheme: 'white', lookupFontSize: 16, glossHideMode: 1,
  speechAccent: 'en-US', speechRate: 1, lastCsvExportAt: 0,
  userLevel: WordLevel.Foundational,
  showRuby: true,
  showHighlights: true,
  showKnownHighlights: true,
  targetLang: 'zh-CN',
  translationFontSize: 0.6,
  translationColor: '#6b7280',
  highlightColors: ['#dcfce7', '#bbf7d0', '#86efac', '#4ade80', '#22c55e'],
  knownHighlightColors: ['#013F99', '#016AB3', '#028FC7', '#20ACD3', '#80CBE1', 'transparent', 'transparent'],
  customHighlightPalettes: [],
  customKnownHighlightPalettes: [],
  shortcutShowRuby: 'a',
  shortcutShowHighlights: 's',
  shortcutShowKnownHighlights: 'd',
  knownWordsFileName: 'wordbook.yaml',
  knownWords: {},
  knownWordsUpdatedAt: 0,
  activeDictionaryId: 'stardict-concise-bing-2.4.2'
};

export const AVAILABLE_STARDICTS = [
  {
    id: 'stardict-concise-bing-2.4.2',
    label: 'Concise Bing 2.4.2',
    folder: 'stardict-concise-bing-2.4.2',
    baseName: 'stardict-concise-bing-2.4.2'
  }
] as const;

export const HIGHLIGHT_PALETTES: HighlightPalette[] = [
  {
    id: 'green',
    label: 'Green',
    colors: ['#dcfce7', '#bbf7d0', '#86efac', '#4ade80', '#22c55e']
  },
  {
    id: 'sunset',
    label: 'Sunset',
    colors: ['#bfdbfe', '#93c5fd', '#fcd34d', '#fb923c', '#f87171']
  }
];

export const KNOWN_HIGHLIGHT_PALETTES: HighlightPalette[] = [
  {
    id: 'fresh-green',
    label: 'Fresh Green',
    colors: ['#34593D', '#468C4B', '#7DA66A', '#C6D99C', '#EDF2C2', 'transparent', 'transparent']
  },
  {
    id: 'research-blue',
    label: 'Research Blue',
    colors: ['#013F99', '#016AB3', '#028FC7', '#20ACD3', '#80CBE1', 'transparent', 'transparent']
  }
];
