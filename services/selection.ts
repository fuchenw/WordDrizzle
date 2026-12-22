import {contextNodes} from './context';
import { getLemma } from './textProcessor';

export const extractSelectionWord = (text: string) => {
  const match = text.match(/[a-zA-Z]+(?:'[a-zA-Z]+)?/);
  if (!match) return '';
  return getLemma(match[0]);
};

export function selectionText(doc:Document,selection:Selection){
  if(!selection?.rangeCount)return '';
  const range=selection.getRangeAt(0);
  const container=range.commonAncestorContainer;
  const root=container.nodeType===Node.TEXT_NODE?container.parentElement:container as Element;
  let result='';
  for(const {textNode,separator} of contextNodes(doc,root)){
    if(!range.intersectsNode(textNode))continue;
    const start=textNode===range.startContainer?range.startOffset:0;
    const end=textNode===range.endContainer?range.endOffset:textNode.length;
    result+=separator+textNode.data.slice(start,end);
    if(result.length>512)break;
  }
  return result.trim();
}

export const extractSelectionContext = (doc: Document, selection: Selection) => {
  if (!selection.rangeCount) return selection.toString().trim();
  const range = selection.getRangeAt(0);
  const baseNode =
    (range.commonAncestorContainer.nodeType === Node.ELEMENT_NODE
      ? range.commonAncestorContainer as Element
      : range.commonAncestorContainer.parentElement) || doc.body;
  const contextRoot =
    baseNode.closest?.('p, li, blockquote') ||
    baseNode.closest?.('div') ||
    doc.body;

  let fullText = '';
  let startIndex = -1;
  let endIndex = -1;

  for(const {textNode,separator} of contextNodes(doc,contextRoot)){
    fullText+=separator;
    const nodeText = textNode.textContent || '';
    if (textNode === range.startContainer) {
      startIndex = fullText.length + range.startOffset;
    }
    if (textNode === range.endContainer) {
      endIndex = fullText.length + range.endOffset;
    }
    fullText += nodeText;
  }

  const selectionText = selection.toString().trim();
  if (!fullText.trim()) return selectionText;
  if (startIndex < 0) {
    startIndex = fullText.indexOf(selectionText);
  }
  if (startIndex < 0) {
    startIndex = 0;
  }
  if (endIndex < 0) {
    endIndex = startIndex + selectionText.length;
  }

  const boundaries = /[.!?\u3002\uFF01\uFF1F\r\n]/;
  let start = 0;
  for (let i = Math.max(0, startIndex - 1); i >= 0; i -= 1) {
    if (boundaries.test(fullText[i])) {
      start = i + 1;
      break;
    }
  }
  let end = fullText.length;
  for (let i = Math.min(fullText.length - 1, endIndex); i < fullText.length; i += 1) {
    if (boundaries.test(fullText[i])) {
      end = i + 1;
      break;
    }
  }

  return fullText.slice(start, end).replace(/\s+/g, ' ').trim() || selectionText;
};

export const trimSelectionRange = (range: Range, doc: Document) => {
  const root = range.commonAncestorContainer.nodeType === Node.TEXT_NODE
    ? range.commonAncestorContainer.parentNode
    : range.commonAncestorContainer;
  if (!root) return range;
  const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let startNode: Text | null = null;
  let startOffset = 0;
  let endNode: Text | null = null;
  let endOffset = 0;

  while (walker.nextNode()) {
    const node = walker.currentNode as Text;
    if (!range.intersectsNode(node) || node.parentElement?.closest('rt')) continue;
    const text = node.textContent || '';
    let sliceStart = 0;
    let sliceEnd = text.length;
    if (node === range.startContainer) {
      sliceStart = range.startOffset;
    }
    if (node === range.endContainer) {
      sliceEnd = range.endOffset;
    }
    if (sliceEnd <= sliceStart) continue;
    const slice = text.slice(sliceStart, sliceEnd);
    if (!startNode) {
      for (let i = 0; i < slice.length; i += 1) {
        if (!/\s/.test(slice[i])) {
          startNode = node;
          startOffset = sliceStart + i;
          break;
        }
      }
    }
    for (let i = slice.length - 1; i >= 0; i -= 1) {
      if (!/\s/.test(slice[i])) {
        endNode = node;
        endOffset = sliceStart + i + 1;
        break;
      }
    }
  }

  if (!startNode || !endNode) return range;
  const trimmed = doc.createRange();
  trimmed.setStart(startNode, startOffset);
  trimmed.setEnd(endNode, endOffset);
  return trimmed.collapsed ? range : trimmed;
};

export const getNonWhitespaceRanges = (range: Range, doc: Document) => {
  const segments: Range[] = [];
  const root = range.commonAncestorContainer.nodeType === Node.TEXT_NODE
    ? range.commonAncestorContainer.parentNode
    : range.commonAncestorContainer;
  if (!root) return segments;
  const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  while (walker.nextNode()) {
    const node = walker.currentNode as Text;
    if (!range.intersectsNode(node)) continue;
    if (node.parentElement?.closest('rt')) continue;
    const text = node.textContent || '';
    if (!text) continue;
    const startOffset = node === range.startContainer ? range.startOffset : 0;
    const endOffset = node === range.endContainer ? range.endOffset : text.length;
    if (endOffset <= startOffset) continue;
    const slice = text.slice(startOffset, endOffset);
    const matches = slice.matchAll(/\S+/g);
    for (const match of matches) {
      if (match.index === undefined) continue;
      const segStart = startOffset + match.index;
      const segEnd = segStart + match[0].length;
      const segment = doc.createRange();
      segment.setStart(node, segStart);
      segment.setEnd(node, segEnd);
      segments.push(segment);
    }
  }
  return segments;
};
