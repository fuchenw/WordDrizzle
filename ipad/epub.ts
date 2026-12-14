declare const JSZip: typeof import('jszip');

namespace Ipad {
  export interface Ebook {
    title: string;
    chapters: string[];
    load: (index: number) => Promise<string[]>;
  }

  function xml(raw: string): Document {
    // Never mount EPUB markup. Only extract text from detached XML documents.
    const safe = raw.replace(/<!DOCTYPE[^>]*>/ig, '').replace(/&nbsp;/gi, ' ')
      .replace(/&(?!(?:amp|lt|gt|quot|apos|#\d+|#x[\da-f]+);)/gi, '&amp;');
    const doc = new DOMParser().parseFromString(safe, 'application/xml');
    if (!doc.documentElement || tags(doc, 'parsererror').length) throw new Error('EPUB XML 格式有误');
    return doc;
  }

  function tags(doc: Document, tag: string) {
    return doc.getElementsByTagNameNS('*', tag);
  }

  function resolvePath(base: string, href: string) {
    const parts = base.split('/');
    parts.pop();
    const path = decodeURIComponent(href.split('#')[0].split('?')[0]);
    if (/^(\/|[a-z]+:)/i.test(path)) throw new Error('书中包含外部章节');
    path.split('/').forEach(part => {
      if (part === '..') parts.pop();
      else if (part && part !== '.') parts.push(part);
    });
    return parts.join('/');
  }

  // Bound the number of word nodes in the live DOM, including for single-chapter books.
  function pages(doc: Document): string[] {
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
    const result: string[] = [];
    const text = chunks.join('').replace(/ *\n[\s\n]*/g, '\n').trim();
    let start = 0;
    while (start < text.length) {
      let end = Math.min(text.length, start + 1300);
      if (end < text.length) {
        const line = text.lastIndexOf('\n', end);
        const space = text.lastIndexOf(' ', end);
        if (line > start + 780) end = line;
        else if (space > start + 780) end = space;
        if (/[\uD800-\uDBFF]/.test(text.charAt(end - 1))) end--;
      }
      result.push(text.slice(start, end).trim());
      start = end;
    }
    return result.length ? result : ['本节没有可显示的文字，请翻到下一节。'];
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
    const items = tags(opf, 'item');
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (/html/i.test(item.getAttribute('media-type') || '')) {
        manifest[item.getAttribute('id') || ''] = item.getAttribute('href') || '';
      }
    }
    const chapters: string[] = [];
    const refs = tags(opf, 'itemref');
    for (let i = 0; i < refs.length; i++) {
      const href = manifest[refs[i].getAttribute('idref') || ''];
      if (href) chapters.push(resolvePath(path, href));
    }
    if (!chapters.length) throw new Error('未找到可读的文字章节');
    return {
      title: title && title.textContent ? title.textContent : name,
      chapters,
      async load(index: number) {
        return pages(xml(await read(chapters[index])));
      }
    };
  }
}
