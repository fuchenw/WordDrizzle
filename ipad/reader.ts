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
  const benchMode = document.body.getAttribute('data-wd-bench') === '1';
  const prefix = benchMode ? 'worddrizzle.ios9.bench.' : 'worddrizzle.ios9.';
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

  type MeasuredAction = 'lookup' | 'rating' | 'page' | 'chapter';
  interface TapSample {
    action: MeasuredAction;
    touchend: number;
    handlerStart: number;
    handlerEnd: number;
    nextRAF: number;
  }
  const bench = benchMode ? setupBench() : null;

  function setupBench() {
    const perf = window.performance;
    let last = Date.now();
    const time = perf && typeof perf.now === 'function'
      ? () => perf.now() : () => { last = Math.max(last, Date.now()); return last; };
    const panel = document.createElement('div');
    panel.id = 'wd-bench-panel';
    document.body.appendChild(panel);
    const state = { time, panel, samples: [] as TapSample[], duplicateClicks: 0, cancelledGestures: 0 };
    const snapshot = () => ({
      samples: state.samples.map(sample => ({
        action: sample.action, touchend: sample.touchend, handlerStart: sample.handlerStart,
        handlerEnd: sample.handlerEnd, nextRAF: sample.nextRAF,
      })),
      duplicateClicks: state.duplicateClicks,
      cancelledGestures: state.cancelledGestures,
    });
    Object.defineProperty(window, '__WD_METRICS__', { value: Object.freeze({ snapshot }) });
    paintBench(state);
    return state;
  }

  function paintBench(state: { panel: HTMLElement; samples: TapSample[]; duplicateClicks: number; cancelledGestures: number }) {
    const samples = state.samples;
    const latest = samples.length ? samples[samples.length - 1] : null;
    const title = '触控诊断 · 样本 ' + samples.length;
    const label = { lookup: '点词', rating: '评级', page: '同章', chapter: '跨章' };
    const ms = (value: number) => value.toFixed(1) + 'ms';
    state.panel.textContent = title + (latest
      ? '\n' + label[latest.action] + ' · 抬手 → 下一帧 ' + ms(latest.nextRAF - latest.touchend) +
        '\n等待 ' + ms(latest.handlerStart - latest.touchend) + ' · 处理 ' + ms(latest.handlerEnd - latest.handlerStart)
      : '\n请轻点正文、评级或翻页') +
      '\n拦截点击 ' + state.duplicateClicks + ' · 取消手势 ' + state.cancelledGestures;
  }

  function beginSample(action: MeasuredAction, touchend?: number): TapSample | undefined {
    if (!bench || touchend === undefined) return;
    const handlerStart = bench.time();
    return { action, touchend, handlerStart, handlerEnd: handlerStart, nextRAF: handlerStart };
  }

  function finishSample(sample?: TapSample) {
    const state = bench;
    if (!sample || !state) return;
    sample.handlerEnd = state.time();
    // Ignore event/rAF-provided timestamps, which can use different origins on old WebKit.
    window.requestAnimationFrame(() => {
      sample.nextRAF = state.time();
      state.samples.push(sample);
      if (state.samples.length > 256) state.samples.shift();
      paintBench(state);
    });
  }

  // One delegated tracker for the entire reader, including taps on a word's gloss.
  // Tracking across controls matters: a second finger can land outside the first one.
  interface TapNode extends HTMLElement { wdTap?: (node: HTMLElement, touchend?: number) => void }
  interface Tap { node: TapNode; id: number; x: number; y: number; at: number; cancelled: boolean }
  let tracking: Tap | null = null;
  let mouseDown: EventTarget | null = null;
  const recent: Tap[] = [];
  function bindFastTap(node: TapNode, handler: (node: HTMLElement, touchend?: number) => void) {
    node.wdTap = handler;
  }
  function nativeControl(target: EventTarget | null) {
    for (let node = target as HTMLElement | null; node; node = node.parentElement) {
      if (/^(INPUT|TEXTAREA|SELECT|OPTION|LABEL)$/.test(node.tagName) || node.isContentEditable) return true;
    }
    return false;
  }
  function tapNode(target: EventTarget | null) {
    let action: TapNode | null = null;
    for (let node = target as TapNode | null; node; node = node.parentElement) {
      if (node.hidden || (node as HTMLButtonElement).disabled) return null;
      if (node.wdTap) action = node;
    }
    return action;
  }
  function near(tap: Tap, point: Touch | MouseEvent) {
    return Math.abs(point.clientX - tap.x) <= 10 && Math.abs(point.clientY - tap.y) <= 10;
  }
  function expireTaps(now: number) {
    while (recent.length && (now - recent[0].at >= 450 || now < recent[0].at)) recent.shift();
  }
  // Keep one short-lived click guard per gesture, including cancelled gestures.
  // Otherwise a late click can resurrect a long press or hit a newly exposed control.
  function finishTap(now: number, cancelled: boolean) {
    if (!tracking) return;
    expireTaps(now);
    tracking.at = now;
    recent.push(tracking);
    tracking = null;
    if (bench && cancelled) {
      bench.cancelledGestures++;
      paintBench(bench);
    }
  }
  document.addEventListener('touchstart', event => {
    mouseDown = null;
    if (event.touches.length > 1 && tracking) {
      tracking.cancelled = true;
      return;
    }
    tracking = null;
    const node = tapNode(event.target);
    const touch = event.touches[0];
    if (!node || !touch || nativeControl(event.target)) return;
    tracking = { node, id: touch.identifier, x: touch.clientX, y: touch.clientY,
      at: Date.now(), cancelled: event.touches.length !== 1 };
  }, true);
  document.addEventListener('touchmove', event => {
    const touch = event.touches[0];
    if (tracking && (event.touches.length !== 1 || touch.identifier !== tracking.id || !near(tracking, touch))) {
      tracking.cancelled = true;
    }
  }, true);
  document.addEventListener('touchcancel', () => finishTap(Date.now(), true), true);
  document.addEventListener('touchend', event => {
    const tap = tracking;
    if (!tap) return;
    const touchend = bench ? bench.time() : undefined;
    if (event.touches.length) {
      tap.cancelled = true;
      return;
    }
    const end = event.changedTouches[0];
    const now = Date.now();
    const valid = !tap.cancelled && now - tap.at < 500 && event.changedTouches.length === 1 &&
      end.identifier === tap.id && near(tap, end) && tapNode(event.target) === tap.node;
    finishTap(now, !valid);
    if (!valid) return;
    if (event.cancelable) event.preventDefault();
    tap.node.wdTap!(tap.node, touchend);
  }, true);

  // Optional positive mouse signal on hybrid devices. Legacy WebKit needs
  // only the touch and click paths, not a PointerEvent constructor/polyfill.
  if ('onpointerdown' in document) {
    document.addEventListener('pointerdown', event => {
      mouseDown = event.pointerType === 'mouse' ? event.target : null;
    }, true);
  }
  document.addEventListener('click', event => {
    const physicalMouse = mouseDown && mouseDown === event.target;
    mouseDown = null;
    if (nativeControl(event.target)) return;
    const node = tapNode(event.target);
    expireTaps(Date.now());
    if (!physicalMouse && !(event.isTrusted && event.detail === 0)) {
      for (let i = 0; i < recent.length; i++) {
        if (recent[i].node === node || near(recent[i], event)) {
          if (event.cancelable) event.preventDefault();
          event.stopImmediatePropagation();
          if (bench) {
            bench.duplicateClicks++;
            paintBench(bench);
          }
          return;
        }
      }
    }
    if (node) node.wdTap!(node);
  }, true);

  function display(screen: 'shelf' | 'reader' | 'preferences') {
    ['shelf', 'reader', 'preferences'].forEach(id => { byId(id).hidden = id !== screen; });
    byId('lookup').hidden = true;
    byId('settings').hidden = screen === 'preferences';
    status('');
    document.body.style.minHeight = '';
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

  function paintWord(span: HTMLElement, word: string) {
    const entry = owns(data.words, word) && data.words[word];
    const rating = owns(words, word) ? words[word] : '';
    span.className = rating ? 'r' + rating : entry && entry[0] > prefs.level ? 'freq' : '';
    const gloss = span.lastElementChild as HTMLElement;
    const text = prefs.ruby && entry && span.className && rating !== 'w' && rating !== 'i'
      ? entry[1].split(/[;,；，]/)[0].slice(0, 12) : '';
    gloss.hidden = !text;
    if (gloss.textContent !== text) gloss.textContent = text;
  }
  function openWord(span: HTMLElement, touchend?: number) {
    const sample = beginSample('lookup', touchend);
    showDefinition(span.getAttribute('data-word')!);
    finishSample(sample);
  }
  function rateWord(rating: string, touchend?: number) {
    const sample = beginSample('rating', touchend);
    const top = window.pageYOffset;
    words[selected] = rating;
    save('words', words);
    byId('lookup').hidden = true;
    // Keys come from the ASCII word tokenizer; a double-quoted selector allows apostrophes.
    const content = byId('content');
    const matches = content.querySelectorAll('span[data-word="' + selected + '"]');
    for (let i = 0; i < matches.length; i++) paintWord(matches[i] as HTMLElement, selected);
    // Hiding repeated glosses can remove a line and clamp the scroll at the
    // bottom. Reserve only the missing tail on this page, never on the next.
    const current = window.pageYOffset;
    if (current !== top) {
      if (current < top && document.documentElement.scrollHeight - window.innerHeight < top) {
        document.body.style.minHeight = Math.ceil(top + window.innerHeight) + 'px';
      }
      window.scrollTo(window.pageXOffset, top);
    }
    finishSample(sample);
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
        const span = document.createElement('span');
        span.textContent = token;
        span.setAttribute('data-word', word);
        const gloss = document.createElement('em');
        gloss.className = 'wd-gloss';
        span.appendChild(gloss);
        paintWord(span, word);
        bindFastTap(span, openWord);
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

  async function navigate(chapter: number, page: number, touchend?: number) {
    if (!book || busy || chapter < 0 || chapter >= book.chapters.length) return;
    const sample = beginSample(chapter === position.chapter ? 'page' : 'chapter', touchend);
    busy = true;
    status('正在读取…');
    try {
      if (!pages.length || position.chapter !== chapter) pages = await book.load(chapter);
      position = { chapter, page: page < 0 ? pages.length - 1 : Math.min(page, pages.length - 1) };
      display('reader');
      renderPage();
      // A chapter sample includes async load/decompression and DOM rendering.
      finishSample(sample);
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
  function nextPage(touchend?: number) {
    if (position.page + 1 < pages.length) navigate(position.chapter, position.page + 1, touchend);
    else navigate(position.chapter + 1, 0, touchend);
  }
  function previousPage(touchend?: number) {
    if (position.page) navigate(position.chapter, position.page - 1, touchend);
    else navigate(position.chapter - 1, -1, touchend);
  }
  bindFastTap(byId('next'), (_, touchend) => nextPage(touchend));
  bindFastTap(byId('prev'), (_, touchend) => previousPage(touchend));
  document.addEventListener('keydown', event => {
    if (byId('reader').hidden || !byId('lookup').hidden || busy || event.defaultPrevented ||
        event.altKey || event.ctrlKey || event.metaKey || event.shiftKey ||
        nativeControl(event.target)) return;
    if (event.key === 'ArrowRight' || event.keyCode === 39) nextPage();
    else if (event.key === 'ArrowLeft' || event.keyCode === 37) previousPage();
    else return;
    event.preventDefault();
  });
  chapterMenu.onchange = () => navigate(chapterMenu.selectedIndex, 0);
  bindFastTap(byId('close'), () => { byId('lookup').hidden = true; });

  '12345wi'.split('').forEach(rating => {
    const button = document.createElement('button');
    button.textContent = rating;
    bindFastTap(button, (_, touchend) => rateWord(rating, touchend));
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
