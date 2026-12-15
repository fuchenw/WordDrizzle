declare const JSZip: typeof import('jszip');

namespace Ipad {
  export interface Ebook {
    title: string;
    chapters: string[];
    load: (index: number) => Promise<string>;
  }

  function xml(raw: string): Document {
    // Never mount EPUB markup. Only extract text from detached XML documents.
    const safe = raw.replace(/<!DOCTYPE[^>]*>/ig, '').replace(/&nbsp;/gi, ' ')
      .replace(/&(?!(?:amp|lt|gt|quot|apos|#\d+|#x[\da-f]+);)/gi, '&amp;');
    const doc = new DOMParser().parseFromString(safe, 'application/xml');
    if (!doc.documentElement || tags(doc, 'parsererror').length) throw new Error('EPUB XML 格式有误');
    return doc;
  }

  function tags(doc: Document | Element, tag: string) {
    return doc.getElementsByTagNameNS('*', tag);
  }

  function resolvePath(base: string, href: string) {
    const parts = base.split('/');
    parts.pop();
    const path = decodeURIComponent(href.trim().split('#')[0].split('?')[0]);
    if (!path) return base; // A fragment-only link targets this document.
    if (/^(\/|[a-z][a-z0-9+.\-]*:)/i.test(path) || /\\/.test(path)) throw new Error('书中包含外部章节');
    const segments = path.split('/');
    for (let i = 0; i < segments.length; i++) {
      const part = segments[i];
      if (part === '..') {
        if (!parts.length) throw new Error('章节超出 EPUB 根目录');
        parts.pop();
      }
      else if (part && part !== '.') parts.push(part);
    }
    return parts.join('/');
  }

  function label(node: Element | null): string {
    return node ? (node.textContent || '').replace(/\s+/g, ' ').trim() : '';
  }

  function childOf(node: Element, name: string): Element | null {
    for (let child = node.firstChild; child; child = child.nextSibling) {
      if (child.nodeType === 1 && (child as Element).localName === name) return child as Element;
    }
    return null;
  }

  function tocRoot(doc: Document, ncx: boolean): Element | null {
    if (ncx) return tags(doc, 'navMap')[0] || null;
    const navs = tags(doc, 'nav');
    let untyped: Element | null = null;
    for (let i = 0; i < navs.length; i++) {
      const nav = navs[i];
      const type = nav.getAttributeNS('http://www.idpf.org/2007/ops', 'type') ||
        nav.getAttribute('epub:type') || nav.getAttribute('role') || '';
      if (/(^|\s)(toc|doc-toc)(\s|$)/.test(type)) return nav;
      if (!type && !untyped) untyped = nav;
    }
    return untyped;
  }

  function collectTitles(doc: Document, path: string, ncx: boolean, titles: Record<string, string>) {
    const root = tocRoot(doc, ncx);
    if (!root) return;
    const nodes = tags(root, ncx ? 'navPoint' : 'a');
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      const link = ncx ? childOf(node, 'content') : node;
      const href = link && link.getAttribute(ncx ? 'src' : 'href');
      const title = label(ncx ? childOf(node, 'navLabel') : node);
      if (!href || !title) continue;
      let target: string;
      try { target = resolvePath(path, href); }
      catch (_) { continue; } // A malformed/external entry must not discard its siblings.
      // The reader navigates by physical spine item, not by in-document fragment.
      // First link wins, with EPUB3 navigation taking precedence over legacy NCX.
      if (titles[target]) continue;
      let depth = ncx ? 0 : -1;
      for (let p = node.parentNode; p && p !== root; p = p.parentNode) {
        if ((p as Element).localName === (ncx ? 'navPoint' : 'li')) depth++;
      }
      titles[target] = depth > 0 ? new Array(Math.min(depth, 8) + 1).join('↳') + ' ' + title : title;
    }
  }

  function firstHeading(doc: Document): string {
    const body = tags(doc, 'body')[0];
    if (!body) return '';
    const nodes = body.getElementsByTagName('*');
    for (let i = 0; i < nodes.length; i++) {
      if (/^h[1-3]$/i.test(nodes[i].localName)) {
        const title = label(nodes[i]);
        if (title) return title;
      }
    }
    return '';
  }

  function chapterText(doc: Document): string {
    const body = tags(doc, 'body')[0];
    if (!body) throw new Error('章节缺少正文');
    const chunks: string[] = [];
    function visit(node: Node) {
      if (node.nodeType === 3) {
        chunks.push((node.nodeValue || '').replace(/\s+/g, ' '));
        return;
      }
      if (node.nodeType !== 1) return;
      const tag = (node as Element).localName.toLowerCase();
      if (/^(script|style|rt|svg|iframe|object|noscript|audio|video)$/.test(tag)) return;
      const block = /^(p|div|li|h[1-6]|br|blockquote|tr|section|pre)$/.test(tag);
      if (block) chunks.push('\n');
      for (let child = node.firstChild; child; child = child.nextSibling) visit(child);
      if (block) chunks.push('\n');
    }
    visit(body);
    return chunks.join('').replace(/ *\n[\s\n]*/g, '\n').trim();
  }

  export async function openBook(source: ArrayBuffer | string, name: string): Promise<Ebook> {
    const archive = await JSZip.loadAsync(source, { base64: typeof source === 'string' });
    function read(path: string) {
      const file = archive.file(path);
      if (!file) throw new Error('书中缺少文件 ' + path);
      return file.async('string');
    }
    const container = xml(await read('META-INF/container.xml'));
    const root = tags(container, 'rootfile')[0];
    const path = root && root.getAttribute('full-path');
    if (!path) throw new Error('找不到 EPUB 目录');
    const opf = xml(await read(path));
    const title = tags(opf, 'title')[0];
    const manifest: Record<string, string> = Object.create(null);
    const spine = tags(opf, 'spine')[0];
    const toc = spine && spine.getAttribute('toc');
    let navHref = '';
    let ncxHref = '';
    const items = tags(opf, 'item');
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      const href = item.getAttribute('href') || '';
      if (/(^|\s)nav(\s|$)/.test(item.getAttribute('properties') || '')) navHref = href;
      if (toc && item.getAttribute('id') === toc) ncxHref = href;
      if (/html/i.test(item.getAttribute('media-type') || '')) {
        manifest[item.getAttribute('id') || ''] = href;
      }
    }
    const paths: string[] = [];
    const refs = tags(opf, 'itemref');
    for (let i = 0; i < refs.length; i++) {
      const href = manifest[refs[i].getAttribute('idref') || ''];
      if (href) paths.push(resolvePath(path, href));
    }
    if (!paths.length) throw new Error('未找到可读的文字章节');
    const titles: Record<string, string> = Object.create(null);
    const tocFiles = [navHref, ncxHref];
    for (let i = 0; i < tocFiles.length; i++) {
      if (!tocFiles[i]) continue;
      try {
        const tocPath = resolvePath(path, tocFiles[i]);
        collectTitles(xml(await read(tocPath)), tocPath, i === 1, titles);
      } catch (_) { /* Optional navigation may be missing or invalid. */ }
    }
    const chapters: string[] = [];
    for (let i = 0; i < paths.length; i++) {
      const chapter = paths[i];
      // Only inspect unmatched chapters, one at a time; never keep their DOMs.
      if (!titles[chapter]) {
        try { titles[chapter] = firstHeading(xml(await read(chapter))); }
        catch (_) { /* Keep the menu usable even if one chapter is unreadable. */ }
      }
      chapters.push(titles[chapter] || '第 ' + (i + 1) + ' 节');
    }
    return {
      title: title && title.textContent ? title.textContent : name,
      chapters,
      async load(index: number) {
        return chapterText(xml(await read(paths[index])));
      }
    };
  }
}
