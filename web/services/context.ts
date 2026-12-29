// Walk the original text, skipping injected glosses. Keep inline spans joined
// and preserve a separator at block boundaries, including nested line breaks.
export function* contextNodes(doc: Document, root: Element) {
  const walker = doc.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
  const blocks = 'p,div,h1,h2,h3,h4,h5,h6,li,blockquote,tr';
  let previous: Element | null;
  let split = false;
  while (walker.nextNode()) {
    const node = walker.currentNode;
    if (node.nodeType === Node.ELEMENT_NODE) {
      if (node.nodeName.toLowerCase() === 'br') split = true;
      continue;
    }
    if (node.parentElement?.closest('rt,script,style')) continue;
    const block = node.parentElement?.closest(blocks);
    yield {
      textNode: node as Text,
      separator: split || (previous !== undefined && previous !== block) ? ' ' : ''
    };
    previous = block;
    split = false;
  }
}
