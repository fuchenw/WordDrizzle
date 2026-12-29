import { rememberSourceText, inheritSourceText, sourceWordCfi } from './sourceCfi';
import { contextNodes } from './context';
import { FrequencyTable, resolveWordLevel } from './dictionary';
import { resolveLemma } from './lemmatizer';
import { DictEntry, KnownWordsMap, KnownWordStatus, WordLevel } from '../types';

export const getLemma = resolveLemma;

export const truncateDefinition = (definition: string, maxSegments = 2): string => {
  const text = definition.replace(/\s+/g, ' ').trim();
  if (!text) return '';
  const compact = text.replace(/\s*([;,\uFF1B\uFF0C])\s*/g, '$1');
  let count = 0;
  let cutIndex = compact.length;
  for (let i = 0; i < compact.length; i += 1) {
    if (/[;,\uFF1B\uFF0C]/.test(compact[i])) {
      count += 1;
      if (count === maxSegments) {
        cutIndex = i;
        break;
      }
    }
  }
  const trimmed = compact
    .slice(0, cutIndex)
    .replace(/[;,\uFF1B\uFF0C\s]+$/g, '')
    .trim();
  return trimmed.replace(/;/g, '\uFF1B');
};

export const extractSentenceContext = (doc: Document, ruby: HTMLElement, rb: HTMLElement) => {
  const contextRoot = ruby.closest('p, li, blockquote') || ruby.closest('div') || doc.body;

  let fullText = '';
  let wordStart = -1;
  const wordLength = rb.textContent?.length || 0;

  for (const { textNode, separator } of contextNodes(doc, contextRoot)) {
    fullText += separator;
    const nodeText = textNode.textContent || '';
    if (rb.contains(textNode)) {
      wordStart = fullText.length;
    }
    fullText += nodeText;
  }

  if (!fullText.trim()) return '';
  if (wordStart < 0) {
    return fullText.replace(/\s+/g, ' ').trim();
  }

  const boundaries = /[.!?\u3002\uFF01\uFF1F\r\n]/;
  let start = 0;
  for (let i = wordStart - 1; i >= 0; i -= 1) {
    if (boundaries.test(fullText[i])) {
      start = i + 1;
      break;
    }
  }
  let end = fullText.length;
  const searchFrom = Math.min(fullText.length - 1, wordStart + wordLength);
  for (let i = searchFrom; i < fullText.length; i += 1) {
    if (boundaries.test(fullText[i])) {
      end = i + 1;
      break;
    }
  }

  return fullText.slice(start, end).replace(/\s+/g, ' ').trim();
};

export const applyWordDecoration = (
  ruby: HTMLElement,
  status: KnownWordStatus | undefined,
  entry: DictEntry | undefined,
  userLevel: WordLevel | -1,
  mode = 1,
  frequencyTable?: FrequencyTable | null
) => {
  const surface = ruby.dataset.surface || ruby.dataset.word || '';
  const resolvedLevel = !status ? resolveWordLevel(surface, entry, frequencyTable) : undefined;
  const level = !status && resolvedLevel !== undefined && resolvedLevel > userLevel ? String(resolvedLevel) : '';
  ruby.className = 'dialect-word' + (status ? ' known-' + status : level ? ' level-' + level : '');
  ruby.dataset.level = level;
  ruby.dataset.knownStatus = status || '';
  const existing = ruby.querySelector<HTMLElement>('.dialect-rt');
  if (
    (!level && !status) ||
    status === 'w' ||
    status === 'i' ||
    (mode >= 1 && status === '5') ||
    (mode === 2 && (status === '3' || status === '4')) ||
    !entry?.definition
  ) {
    existing?.remove();
    return;
  }
  const rt = existing || ruby.ownerDocument.createElement('rt');
  rt.className = 'dialect-rt';
  rt.textContent = truncateDefinition(entry.definition);
  rt.style.userSelect = 'none';
  if (!existing) ruby.appendChild(rt);
};

// The core dialectic rendering logic
// This runs inside the iframe context usually, or on the DOM nodes passed to it
export const processNode = async (
  node: Node,
  knownWords: KnownWordsMap,
  userLevel: WordLevel | -1,
  doc: Document,
  dictionary: Record<string, DictEntry>,
  onWordClick: (word: string, rect: DOMRect, context: string, surface?: string, sourceCfi?: string) => void,
  mode = 1,
  frequencyTable?: FrequencyTable | null,
  rawCfi?: (range:Range)=>string
) => {
  const treeWalker = doc.createTreeWalker(node, NodeFilter.SHOW_TEXT);
  const nodesToReplace: { textNode: Text; words: string[] }[] = [];

  while (treeWalker.nextNode()) {
    const textNode = treeWalker.currentNode as Text;
    if (textNode.parentElement?.closest('ruby, rt, script, style, textarea, svg, math')) {
      continue;
    }

    if(rawCfi)rememberSourceText(textNode,rawCfi);
    // Only process if it contains words
    if (/[a-zA-Z]/.test(textNode.textContent || '')) {
      const words = (textNode.textContent || '').split(/(\b[a-zA-Z]+[']?[a-zA-Z]*\b)/g);
      nodesToReplace.push({ textNode, words });
    }
  }

  // Replace nodes (must be done after traversal to avoid infinite loops)
  node.addEventListener('click', (event) => {
    const ruby = (event.target as Element)?.closest<HTMLElement>('.dialect-word');
    if (!ruby || !doc.getSelection()?.isCollapsed) return;
    event.preventDefault();
    event.stopPropagation();
    const rb = ruby.firstElementChild as HTMLElement;
    onWordClick(ruby.dataset.word, ruby.getBoundingClientRect(), extractSentenceContext(doc, ruby, rb), ruby.dataset.surface,sourceWordCfi(rb));
  });
  let start = performance.now();
  for (const { textNode, words } of nodesToReplace) {
    const fragment = doc.createDocumentFragment();
    let offset=0;
    for (const segment of words) {
      if (performance.now() - start > 12) {
        await new Promise<void>((resolve) => window.requestAnimationFrame(() => resolve()));
        if (!doc.defaultView) return;
        start = performance.now();
      }
      if (!/^[a-zA-Z]/.test(segment)) {
        if(segment){const replacement=doc.createTextNode(segment);inheritSourceText(textNode,replacement,offset);fragment.appendChild(replacement);}
        offset+=segment.length;
        continue;
      }
      const cleanWord = getLemma(segment, dictionary, knownWords);
      const dictEntry = Object.hasOwn(dictionary, cleanWord) ? dictionary[cleanWord] : undefined;
      const knownStatus = Object.hasOwn(knownWords, cleanWord) ? knownWords[cleanWord] : undefined;

      const ruby = doc.createElement('ruby');
      ruby.dataset.word = cleanWord;
      ruby.dataset.surface = segment.toLowerCase();
      ruby.style.cursor = 'pointer';
      ruby.style.transition = 'all 0.2s';

      const rb = doc.createElement('rb');
      rb.className = 'dialect-rb';
      rb.textContent = segment;
      if(rb.firstChild)inheritSourceText(textNode,rb.firstChild as Text,offset);
      offset+=segment.length;

      ruby.appendChild(rb);

      applyWordDecoration(ruby, knownStatus, dictEntry, userLevel, mode, frequencyTable);

      fragment.appendChild(ruby);
    }
    if (textNode.parentNode) {
      textNode.parentNode.replaceChild(fragment, textNode);
    }
  }
};
