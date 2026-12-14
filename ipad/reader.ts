namespace Ipad {
  interface PackedBook { name: string; size: number; source: string }
  type Words = Record<string, string>;
  type Dictionary = Record<string, [number, string]>;
  interface Position { chapter: number; page: number }

  const byId = (id: string) => document.getElementById(id)!;
  const input = (id: string) => byId(id) as HTMLInputElement;
  const chapterMenu = byId('chapter') as HTMLSelectElement;
  const data = JSON.parse(byId('data').textContent!) as { books: PackedBook[]; words: Dictionary };
  byId('data').textContent = '';
  const owns = (obj: object, key: string) => Object.prototype.hasOwnProperty.call(obj, key);
  const prefix = 'worddrizzle.ios9.';
  const status = (message: string) => { byId('message').textContent = message; };
  const warn = () => { byId('warning').textContent = '无法使用本地存储。进度和词书可能只在本次阅读时有效。'; };
  const session: Record<string, string> = {};
  function read<T>(key: string, fallback: T): T {
    try {
      const raw = session[key] || localStorage.getItem(prefix + key);
      if (raw) return JSON.parse(raw);
    } catch (_) { warn(); }
    return fallback;
  }
  function save(key: string, value: unknown) {
    session[key] = JSON.stringify(value);
    try { localStorage.setItem(prefix + key, session[key]); } catch (_) { warn(); }
  }

  const prefs = read('preferences', { size: 21, ruby: true, level: 0 });
  const words: Words = read('words', {});
  let book: Ebook | null = null;
  let key = '';
  let position: Position = { chapter: 0, page: 0 };
  let pages: string[] = [];
  let selected = '';
  let busy = false;

  function display(screen: 'shelf' | 'reader' | 'preferences') {
    ['shelf', 'reader', 'preferences'].forEach(id => { byId(id).hidden = id !== screen; });
    byId('lookup').hidden = true;
    byId('settings').hidden = screen === 'preferences';
    status('');
    window.scrollTo(0, 0);
  }

  function wordKey(token: string): string {
    const term = token.toLowerCase();
    const alternatives = [term, term.replace(/'s$/, ''), term.replace(/ies$/, 'y'),
      term.replace(/s$/, ''), term.replace(/es$/, ''), term.replace(/(ed|ing)$/, ''),
      term.replace(/(ed|ing)$/, 'e'), term.replace(/(.)\1(ing|ed)$/, '$1')];
    for (let i = 0; i < alternatives.length; i++) {
      const candidate = alternatives[i];
      if (owns(words, candidate) || owns(data.words, candidate)) return candidate;
    }
    return term;
  }

  function showDefinition(word: string) {
    selected = word;
    byId('term').textContent = word;
    byId('definition').textContent = owns(data.words, word) ? data.words[word][1] : '本地词典未收录，可直接标记。';
    byId('lookup').hidden = false;
  }

  function renderPage() {
    if (!book) return;
    const content = byId('content');
    content.textContent = '';
    content.style.fontSize = prefs.size + 'px';
    pages[position.page].split('\n').forEach(line => {
      const paragraph = document.createElement('p');
      line.split(/([a-zA-Z]+(?:'[a-zA-Z]+)?)/g).forEach((token, i) => {
        if (i % 2 === 0) {
          paragraph.appendChild(document.createTextNode(token));
          return;
        }
        const word = wordKey(token);
        const entry = owns(data.words, word) && data.words[word];
        const rating = owns(words, word) ? words[word] : '';
        const span = document.createElement('span');
        span.textContent = token;
        span.onclick = () => showDefinition(word);
        span.className = rating ? 'r' + rating : entry && entry[0] > prefs.level ? 'freq' : '';
        if (prefs.ruby && entry && span.className && rating !== 'w' && rating !== 'i') {
          const gloss = document.createElement('em');
          gloss.textContent = entry[1].split(/[;,；，]/)[0].slice(0, 12);
          span.appendChild(gloss);
        }
        paragraph.appendChild(span);
      });
      content.appendChild(paragraph);
    });
    chapterMenu.selectedIndex = position.chapter;
    byId('progress').textContent = (position.page + 1) + ' / ' + pages.length + ' 页';
    input('prev').disabled = !position.chapter && !position.page;
    input('next').disabled = position.chapter === book.chapters.length - 1 && position.page === pages.length - 1;
    save(key, position);
  }

  async function navigate(chapter: number, page: number) {
    if (!book || busy || chapter < 0 || chapter >= book.chapters.length) return;
    busy = true;
    status('正在读取…');
    try {
      if (!pages.length || position.chapter !== chapter) pages = await book.load(chapter);
      position = { chapter, page: page < 0 ? pages.length - 1 : Math.min(page, pages.length - 1) };
      display('reader');
      renderPage();
    } catch (error) {
      chapterMenu.selectedIndex = position.chapter;
      display('reader');
      status('无法读取本节，请切换章节或返回书架。' + String(error));
    } finally { busy = false; }
  }

  function bookKey(name: string, size: number) { return 'book.' + size + '.' + name; }

  async function start(source: ArrayBuffer | string, name: string, size: number) {
    if (busy) return;
    busy = true;
    status('正在打开书籍…');
    try {
      book = await openBook(source, name);
      key = bookKey(name, size);
      pages = [];
      byId('title').textContent = book.title;
      chapterMenu.textContent = '';
      book.chapters.forEach((path, index) => {
        const label = (index + 1) + ' / ' + book!.chapters.length + ' · ' + path.split('/').pop();
        chapterMenu.add(new Option(label, String(index)));
      });
      const saved = read(key, { chapter: 0, page: 0 });
      busy = false;
      await navigate(Math.min(saved.chapter, book.chapters.length - 1), saved.page);
    } catch (error) {
      book = null;
      status('请使用无 DRM 的文字 EPUB。' + String(error));
    } finally { busy = false; }
  }

  function shelf() {
    if (busy) return;
    book = null;
    pages = [];
    byId('content').textContent = '';
    display('shelf');
    const list = byId('books');
    list.textContent = '';
    data.books.forEach(item => {
      const button = document.createElement('button');
      button.textContent = item.name.replace(/\.epub$/i, '');
      const saved = read<Position | null>(bookKey(item.name, item.size), null);
      const info = document.createElement('small');
      info.textContent = saved ? '继续阅读 · 第 ' + (saved.chapter + 1) + ' 节，第 ' + (saved.page + 1) + ' 页' : '开始阅读';
      button.appendChild(info);
      button.onclick = () => start(item.source, item.name, item.size);
      list.appendChild(button);
    });
  }

  input('file').onchange = () => {
    const file = input('file').files![0];
    if (!file || busy) return;
    input('file').value = '';
    const reader = new FileReader();
    reader.onload = () => start(reader.result as ArrayBuffer, file.name, file.size);
    reader.onerror = () => status('无法读取文件。');
    reader.readAsArrayBuffer(file);
  };
  byId('back').onclick = shelf;
  byId('next').onclick = () => position.page + 1 < pages.length
    ? navigate(position.chapter, position.page + 1) : navigate(position.chapter + 1, 0);
  byId('prev').onclick = () => position.page
    ? navigate(position.chapter, position.page - 1) : navigate(position.chapter - 1, -1);
  chapterMenu.onchange = () => navigate(chapterMenu.selectedIndex, 0);
  byId('close').onclick = () => { byId('lookup').hidden = true; };

  '12345wi'.split('').forEach(rating => {
    const button = document.createElement('button');
    button.textContent = rating;
    button.onclick = () => {
      words[selected] = rating;
      save('words', words);
      byId('lookup').hidden = true;
      renderPage();
    };
    byId('ratings').appendChild(button);
  });

  function preview() {
    byId('word-count').textContent = '个人词书 · ' + Object.keys(words).length + ' 条';
    input('wordbook').value = JSON.stringify({ words }, null, 2);
  }

  byId('settings').onclick = () => {
    if (busy) return;
    display('preferences');
    input('size').value = String(prefs.size);
    input('level').value = String(prefs.level);
    input('ruby').checked = prefs.ruby;
    preview();
  };
  byId('merge').onclick = () => {
    try {
      const raw = input('wordbook').value.trim();
      let parsed: Words = Object.create(null);
      if (raw.charAt(0) === '{') {
        const json = JSON.parse(raw);
        parsed = json.words || json;
      } else {
        raw.split(/\r?\n/).forEach(line => {
          const match = line.match(/^\s*([^:#]+):\s*['"]?([1-5wi])['"]?\s*(?:#.*)?$/i);
          if (match) parsed[match[1].trim()] = match[2];
        });
      }
      const valid = Object.keys(parsed).filter(term =>
        term !== '__proto__' && /^[1-5wi]$/i.test(String(parsed[term])));
      if (!valid.length) throw new Error();
      valid.forEach(term => { words[term.toLowerCase()] = String(parsed[term]).toLowerCase(); });
      save('words', words);
      preview();
      status('已合并 ' + valid.length + ' 条。');
    } catch (_) { status('没有有效词条，原词书保持不变。'); }
  };
  byId('done').onclick = () => {
    prefs.size = Number(input('size').value);
    prefs.level = Number(input('level').value);
    prefs.ruby = input('ruby').checked;
    save('preferences', prefs);
    if (book && pages.length) {
      display('reader');
      renderPage();
    } else shelf();
  };
  shelf();
}
