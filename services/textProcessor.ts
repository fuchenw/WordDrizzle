import nlp from 'compromise';
import { DictEntry, KnownWordsMap, KnownWordStatus, WordLevel } from '../types';

const lemmaCache = new Map<string, string>();

export const getLemma = (text: string): string => {
  const cleaned = text.toLowerCase().replace(/[^a-z]/g, '');
  if (!cleaned) return '';
  const cached = lemmaCache.get(cleaned);
  if (cached) return cached;
  const doc = nlp(cleaned);
  const root = doc.verbs().toInfinitive().text() || doc.nouns().toSingular().text() || cleaned;
  if (lemmaCache.size >= 20000) lemmaCache.clear();
  lemmaCache.set(cleaned, root);
  return root;
};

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
  const trimmed = compact.slice(0, cutIndex).replace(/[;,\uFF1B\uFF0C\s]+$/g, '').trim();
  return trimmed.replace(/;/g, '\uFF1B');
};

const extractSentenceContext = (doc: Document, ruby: HTMLElement, rb: HTMLElement) => {
  const contextRoot =
    ruby.closest('p, li, blockquote') ||
    ruby.closest('div') ||
    doc.body;

  const walker = doc.createTreeWalker(contextRoot, NodeFilter.SHOW_TEXT);
  let fullText = '';
  let wordStart = -1;
  const wordLength = rb.textContent?.length || 0;

  while (walker.nextNode()) {
    const textNode = walker.currentNode as Text;
    if (textNode.parentElement?.closest('rt')) {
      continue;
    }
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
  ruby: HTMLElement, status: KnownWordStatus | undefined, entry: DictEntry | undefined, userLevel: WordLevel
) => {
  const level = !status && entry && entry.level > userLevel ? String(entry.level) : '';
  ruby.className = 'dialect-word' + (status ? ' known-' + status : level ? ' level-' + level : '');
  ruby.dataset.level = level;
  ruby.dataset.knownStatus = status || '';
  const existing = ruby.querySelector<HTMLElement>('.dialect-rt');
  if ((!level && !status) || status === 'w' || status === 'i' || !entry?.definition) {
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
export const processNode = (
  node: Node,
  knownWords: KnownWordsMap,
  userLevel: WordLevel,
  doc: Document,
  dictionary: Record<string, DictEntry>,
  onWordClick: (word: string, rect: DOMRect, context: string) => void
) => {
  const treeWalker = doc.createTreeWalker(node, NodeFilter.SHOW_TEXT);
  const nodesToReplace: { textNode: Text; words: string[] }[] = [];

  while (treeWalker.nextNode()) {
    const textNode = treeWalker.currentNode as Text;
    if (textNode.parentElement?.closest('ruby, rt, script, style, textarea, svg, math')) {
      continue;
    }

    // Only process if it contains words
    if (/[a-zA-Z]/.test(textNode.textContent || '')) {
      const words = (textNode.textContent || '').split(/(\b[a-zA-Z]+[']?[a-zA-Z]*\b)/g);
      nodesToReplace.push({ textNode, words });
    }
  }

  // Replace nodes (must be done after traversal to avoid infinite loops)
  nodesToReplace.forEach(({ textNode, words }) => {
    const fragment = doc.createDocumentFragment();

    words.forEach((segment) => {
      const cleanWord = getLemma(segment);
      const dictEntry = Object.hasOwn(dictionary, cleanWord) ? dictionary[cleanWord] : undefined;
      const knownStatus = Object.hasOwn(knownWords, cleanWord) ? knownWords[cleanWord] : undefined;
      const isWord = /^[a-zA-Z]/.test(segment);
      if (isWord) {
        const ruby = doc.createElement('ruby');
        ruby.dataset.word = cleanWord;
        ruby.style.cursor = 'pointer';
        ruby.style.transition = 'all 0.2s';

        const rb = doc.createElement('rb');
        rb.className = 'dialect-rb';
        rb.textContent = segment;

        ruby.appendChild(rb);

        applyWordDecoration(ruby, knownStatus, dictEntry, userLevel);

        // Interaction
        ruby.onclick = (e) => {
          e.preventDefault();
          e.stopPropagation();
          const rect = ruby.getBoundingClientRect();
          const context = extractSentenceContext(doc, ruby, rb);
          onWordClick(cleanWord, rect, context);
        };

        fragment.appendChild(ruby);
      } else {
        fragment.appendChild(doc.createTextNode(segment));
      }
    });

    if (textNode.parentNode) {
      textNode.parentNode.replaceChild(fragment, textNode);
    }
  });
};
