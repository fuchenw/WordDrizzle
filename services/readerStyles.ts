import { KnownWordStatus, UserSettings } from '../types';
import { DEFAULT_SETTINGS } from '../constants';

export const KNOWN_STATUS_OPTIONS: KnownWordStatus[] = ['1', '2', '3', '4', '5', 'w', 'i'];

const hexToRgba = (hex: string, alpha: number) => {
  if (!hex || !hex.startsWith('#') || (hex.length !== 7 && hex.length !== 4)) {
    return hex;
  }
  const normalized = hex.length === 4
    ? `#${hex[1]}${hex[1]}${hex[2]}${hex[2]}${hex[3]}${hex[3]}`
    : hex;
  const r = Number.parseInt(normalized.slice(1, 3), 16);
  const g = Number.parseInt(normalized.slice(3, 5), 16);
  const b = Number.parseInt(normalized.slice(5, 7), 16);
  if (Number.isNaN(r) || Number.isNaN(g) || Number.isNaN(b)) {
    return hex;
  }
  return `rgba(${r}, ${g}, ${b}, ${alpha})`;
};

export const themes={white:['#FFFFFF','#111827'],night:['#151B23','#E2E8F0'],paper:['#F6F1E7','#2C261F']};
export const applyDocumentSettings = (doc: Document, currentSettings: UserSettings) => {
  const [bg,ink]=themes[currentSettings.readerTheme];
  const root=doc.documentElement.style;
  root.setProperty('--page',bg);
  root.setProperty('--ink',ink);
  root.setProperty('--link',currentSettings.readerTheme==='night'?'#93c5fd':'#1d4ed8');
  doc.body.classList.toggle('hide-ruby', !currentSettings.showRuby);
  doc.body.classList.toggle('hide-highlights', !currentSettings.showHighlights);
  doc.body.classList.toggle('hide-known-highlights', !currentSettings.showKnownHighlights);
  const fontSize = currentSettings.translationFontSize ?? DEFAULT_SETTINGS.translationFontSize;
  const selected = currentSettings.translationColor ?? DEFAULT_SETTINGS.translationColor;
  const color = selected !== DEFAULT_SETTINGS.translationColor ? selected :
    currentSettings.readerTheme === 'night' ? '#cbd5e1' : '#475569';
  const reserve = Math.max(fontSize * 1.8, 1.0);
  const highlightColors = currentSettings.highlightColors;
  doc.documentElement.style.setProperty('--ruby-font-size', `${fontSize}em`);
  doc.documentElement.style.setProperty('--ruby-color', color);
  doc.documentElement.style.setProperty('--ruby-reserve', `${reserve}em`);
  highlightColors.forEach((highlightColor, index) => {
    doc.documentElement.style.setProperty(
      `--level-${index}-bg`,
      hexToRgba(highlightColor, 0.3)
    );
  });
  const knownHighlightColors = currentSettings.knownHighlightColors;
  KNOWN_STATUS_OPTIONS.forEach((status, index) => {
    const color = knownHighlightColors[index] || knownHighlightColors[knownHighlightColors.length - 1];
    doc.documentElement.style.setProperty(
      `--known-${status}-bg`,
      hexToRgba(color, currentSettings.readerTheme==='night'?0.22:0.35)
    );
  });
  if (doc.getElementById('worddrizzle-style')) return;
  const style = doc.createElement('style');
  style.id = 'worddrizzle-style';
  doc.head.appendChild(style);
  style.textContent = `
    html,body { background:var(--page)!important; }
    body,p,div,h1,h2,h3,li,span { color:var(--ink)!important; }
    a { color:var(--link)!important; }
    .hide-ruby .dialect-rt { display: none !important; }
    .hide-highlights .dialect-word.level-0 .dialect-rb,
    .hide-highlights .dialect-word.level-1 .dialect-rb,
    .hide-highlights .dialect-word.level-2 .dialect-rb,
    .hide-highlights .dialect-word.level-3 .dialect-rb,
    .hide-highlights .dialect-word.level-4 .dialect-rb {
      background-color: transparent !important;
    }
    .hide-known-highlights .dialect-word.known-1 .dialect-rb,
    .hide-known-highlights .dialect-word.known-2 .dialect-rb,
    .hide-known-highlights .dialect-word.known-3 .dialect-rb,
    .hide-known-highlights .dialect-word.known-4 .dialect-rb,
    .hide-known-highlights .dialect-word.known-5 .dialect-rb,
    .hide-known-highlights .dialect-word.known-w .dialect-rb,
    .hide-known-highlights .dialect-word.known-i .dialect-rb {
      background-color: transparent !important;
    }
    .dialect-word {
      position: relative;
      display: inline-block;
      vertical-align: baseline;
      padding-bottom: var(--ruby-reserve, 1em);
    }
    .dialect-rb { display: inline-block; border-radius: 4px; }
    .dialect-word.level-0 .dialect-rb { background-color: var(--level-0-bg, rgba(220, 252, 231, 0.3)); }
    .dialect-word.level-1 .dialect-rb { background-color: var(--level-1-bg, rgba(187, 247, 208, 0.3)); }
    .dialect-word.level-2 .dialect-rb { background-color: var(--level-2-bg, rgba(134, 239, 172, 0.3)); }
    .dialect-word.level-3 .dialect-rb { background-color: var(--level-3-bg, rgba(74, 222, 128, 0.3)); }
    .dialect-word.level-4 .dialect-rb { background-color: var(--level-4-bg, rgba(34, 197, 94, 0.3)); }
    .dialect-word.known-1 .dialect-rb { background-color: var(--known-1-bg, rgba(30, 58, 138, 0.35)); }
    .dialect-word.known-2 .dialect-rb { background-color: var(--known-2-bg, rgba(29, 78, 216, 0.35)); }
    .dialect-word.known-3 .dialect-rb { background-color: var(--known-3-bg, rgba(37, 99, 235, 0.35)); }
    .dialect-word.known-4 .dialect-rb { background-color: var(--known-4-bg, rgba(96, 165, 250, 0.35)); }
    .dialect-word.known-5 .dialect-rb { background-color: var(--known-5-bg, rgba(191, 219, 254, 0.35)); }
    .dialect-word.known-w .dialect-rb { background-color: var(--known-w-bg, transparent); }
    .dialect-word.known-i .dialect-rb { background-color: var(--known-i-bg, transparent); }
    .dialect-rt {
      position: absolute;
      left: 50%;
      top: 100%;
      transform: translate(-50%, -1.4em);
      font-size: var(--ruby-font-size, 0.6em);
      color: var(--ruby-color, #6b7280);
      user-select: none;
      white-space: nowrap;
      line-height: 1.1;
      pointer-events: auto;
      transition: opacity 0.15s ease, filter 0.15s ease;
      z-index: 2;
    }
    .dialect-rt-overlap { opacity: 0; }
    .dialect-rt-active { opacity: 1; filter: none; z-index: 4; }
    .dialect-rt-muted { opacity: 0; filter: blur(1px); }
    .hide-known-highlights .phrase-highlight-known-1,
    .hide-known-highlights .phrase-highlight-known-2,
    .hide-known-highlights .phrase-highlight-known-3,
    .hide-known-highlights .phrase-highlight-known-4,
    .hide-known-highlights .phrase-highlight-known-5,
    .hide-known-highlights .phrase-highlight-known-w,
    .hide-known-highlights .phrase-highlight-known-i {
      fill: transparent !important;
    }
    .phrase-highlight-known-1 { fill: var(--known-1-bg, rgba(30, 58, 138, 0.35)) !important; }
    .phrase-highlight-known-2 { fill: var(--known-2-bg, rgba(29, 78, 216, 0.35)) !important; }
    .phrase-highlight-known-3 { fill: var(--known-3-bg, rgba(37, 99, 235, 0.35)) !important; }
    .phrase-highlight-known-4 { fill: var(--known-4-bg, rgba(96, 165, 250, 0.35)) !important; }
    .phrase-highlight-known-5 { fill: var(--known-5-bg, rgba(191, 219, 254, 0.35)) !important; }
    .phrase-highlight-known-w { fill: var(--known-w-bg, transparent) !important; }
    .phrase-highlight-known-i { fill: var(--known-i-bg, transparent) !important; }
  `;
};
