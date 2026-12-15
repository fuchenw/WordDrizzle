namespace Ipad {
  interface PackedBook { name: string; size: number; source: string }
  type Words = Record<string, string>;
  type Dictionary = Record<string, [number, string]>;
  interface Position { chapter: number; page: number; offset?: number }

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

  function pageLimit(value: number) {
    return value === 3000 || value === 12000 ? value : 1300;
  }
  const prefs = read('preferences', { size: 21, ruby: true, level: 0, showFreq: true, showKnown: true, pageLimit: 1300 });
  prefs.pageLimit = pageLimit(prefs.pageLimit);
  // M1–M2 preferences have no highlight switches. Only an explicit false opts out.
  prefs.showFreq = prefs.showFreq !== false;
  prefs.showKnown = prefs.showKnown !== false;
  const words: Words = read('words', {});
  let book: Ebook | null = null;
  let key = '';
  let position: Position = { chapter: 0, page: 0 };
  let chapterText = '';
  let pages: number[] = [];
  const anchors: { offset: number; node: HTMLElement }[] = [];
  let restoredTop = 0;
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
    byId('shelf').hidden = screen !== 'shelf';
    byId('reader').hidden = screen !== 'reader';
    byId('preferences').hidden = screen !== 'preferences';
    if (screen === 'reader') document.body.classList.add('reading');
    else document.body.classList.remove('reading');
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
    const frequent = entry && entry[0] > prefs.level;
    span.className = 'wd-word' + (rating ? ' known r' + rating : frequent ? ' freq' : '');
    const gloss = span.lastElementChild as HTMLElement;
    // Retain the text even when hidden so switching layers never rebuilds words.
    const text = entry && (rating || frequent) && rating !== 'w' && rating !== 'i'
      ? entry[1].split(/[;,；，]/)[0].slice(0, 12) : '';
    if (gloss.hidden !== !text) gloss.hidden = !text;
    if (gloss.textContent !== text) gloss.textContent = text;
  }

  function layoutGlosses() {
    if (!prefs.ruby || byId('reader').hidden) return;
    const glosses = byId('content').querySelectorAll('.wd-gloss:not([hidden])');
    // A masked gloss uses visibility:hidden, so it can be measured again as
    // neighbours disappear. Read all boxes before writing any changed classes.
    const changed: Element[] = [];
    let bottom = -Infinity;
    let right = -Infinity;
    for (let i = 0; i < glosses.length; i++) {
      const gloss = glosses[i];
      const rect = gloss.getBoundingClientRect();
      const visible = rect.width > 0 && rect.height > 0;
      const overlaps = visible && rect.top < bottom && rect.left < right + 2;
      if (visible && !overlaps) {
        right = rect.right;
        bottom = rect.bottom;
      }
      if (gloss.classList.contains('wd-gloss-overlap') !== overlaps) changed.push(gloss);
    }
    for (let i = 0; i < changed.length; i++) changed[i].classList.toggle('wd-gloss-overlap');
  }

  let pendingResize = false;
  window.addEventListener('resize', () => {
    if (pendingResize || byId('reader').hidden) return;
    pendingResize = true;
    window.requestAnimationFrame(() => {
      pendingResize = false;
      layoutGlosses();
    });
  });

  function restoreScroll(top: number) {
    // Hiding the gloss layer can shrink the page below its old scroll offset.
    // Reserve only the missing tail on this page, never on the next.
    if (document.documentElement.scrollHeight - window.innerHeight < top && top > 0) {
      document.body.style.minHeight = Math.ceil(top + window.innerHeight) + 'px';
    }
    if (window.pageYOffset !== top) window.scrollTo(window.pageXOffset, top);
  }

  function syncLayers() {
    function set(layer: string, checkbox: string, enabled: boolean) {
      if (enabled) document.body.classList.remove('hide-' + layer);
      else document.body.classList.add('hide-' + layer);
      byId('toggle-' + layer).setAttribute('aria-pressed', String(enabled));
      input(checkbox).checked = enabled;
    }
    set('ruby', 'ruby', prefs.ruby);
    set('freq', 'pref-freq', prefs.showFreq);
    set('known', 'pref-known', prefs.showKnown);
  }

  type Layer = 'ruby' | 'showFreq' | 'showKnown';
  function toggleLayer(layer: Layer) {
    if (busy || byId('reader').hidden) return;
    const top = window.pageYOffset;
    prefs[layer] = !prefs[layer];
    syncLayers();
    save('preferences', prefs);
    layoutGlosses();
    restoreScroll(top);
  }
  bindFastTap(byId('toggle-ruby'), () => toggleLayer('ruby'));
  bindFastTap(byId('toggle-freq'), () => toggleLayer('showFreq'));
  bindFastTap(byId('toggle-known'), () => toggleLayer('showKnown'));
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
    layoutGlosses();
    restoreScroll(top);
    finishSample(sample);
  }

  // Keep only the current chapter and its page starts. Positions use offsets
  // into this text, never the rendered textContent (which includes glosses).
  function pageStarts(text: string, limit: number): number[] {
    const starts: number[] = [];
    let start = 0;
    while (start < text.length) {
      const chunk = text.slice(start, start + limit);
      const first = chunk.search(/\S/);
      if (first >= 0) starts.push(start + first);
      let length = chunk.length;
      if (start + length < text.length) {
        // Same paragraph / word preference as the original 1300 / 780 split.
        const window = text.slice(start, start + limit + 1);
        const line = window.lastIndexOf('\n');
        const space = window.lastIndexOf(' ');
        if (line > limit * .6) length = line;
        else if (space > limit * .6) length = space;
        if (/[\uD800-\uDBFF]/.test(chunk.charAt(length - 1))) length--;
      }
      start += length;
    }
    return starts;
  }

  function seek(offset: number) {
    position.offset = Math.max(0, Math.min(offset, chapterText.length - 1));
    position.page = 0;
    while (position.page + 1 < pages.length && pages[position.page + 1] <= position.offset) position.page++;
  }

  // Record the first line under the sticky toolbar only on leaving the page,
  // never on every scroll event or word rating.
  function rememberPosition() {
    if (!book || !anchors.length || byId('reader').hidden || window.pageYOffset === restoredTop) return;
    const edge = chapterMenu.parentElement!.getBoundingClientRect().bottom;
    let lo = 0, hi = anchors.length;
    while (lo < hi) {
      const mid = (lo + hi) >>> 1;
      if (anchors[mid].node.getBoundingClientRect().top < edge - 1) lo = mid + 1;
      else hi = mid;
    }
    position.offset = anchors[Math.min(lo, anchors.length - 1)].offset;
    restoredTop = window.pageYOffset;
    save(key, position);
  }
  window.addEventListener('pagehide', rememberPosition);

  function restorePosition() {
    if (position.offset !== undefined && position.offset > pages[position.page]) {
      let i = anchors.length - 1;
      while (i > 0 && anchors[i].offset > position.offset) i--;
      const edge = chapterMenu.parentElement!.getBoundingClientRect().bottom;
      window.scrollTo(0, Math.max(0, anchors[i].node.getBoundingClientRect().top + window.pageYOffset - edge));
    }
    restoredTop = window.pageYOffset;
  }

  function renderPage() {
    if (!book) return;
    const content = byId('content');
    content.textContent = '';
    content.style.fontSize = prefs.size + 'px';
    anchors.length = 0;
    let offset = pages[position.page];
    const lines = chapterText.slice(offset, pages[position.page + 1]).trim().split('\n');
    for (let row = 0; row < lines.length; row++) {
      const paragraph = document.createElement('p');
      anchors.push({ offset, node: paragraph });
      const tokens = lines[row].split(/([a-zA-Z]+(?:'[a-zA-Z]+)?)/g);
      for (let i = 0; i < tokens.length; i++) {
        const token = tokens[i];
        offset += token.length;
        if (i % 2 === 0) {
          paragraph.appendChild(document.createTextNode(token));
          continue;
        }
        const word = wordKey(token);
        const span = document.createElement('span');
        anchors.push({ offset: offset - token.length, node: span });
        span.setAttribute('data-word', word);
        const base = document.createElement('span');
        base.className = 'wd-rb';
        base.textContent = token;
        span.appendChild(base);
        const gloss = document.createElement('em');
        gloss.className = 'wd-gloss';
        span.appendChild(gloss);
        paintWord(span, word);
        bindFastTap(span, openWord);
        paragraph.appendChild(span);
      }
      content.appendChild(paragraph);
      offset++; // newline
    }
    chapterMenu.selectedIndex = position.chapter;
    byId('progress').textContent = (position.page + 1) + ' / ' + pages.length + ' 页';
    input('prev').disabled = !position.chapter && !position.page;
    input('next').disabled = position.chapter === book.chapters.length - 1 && position.page === pages.length - 1;
    save(key, position);
    layoutGlosses();
  }

  async function navigate(chapter: number, page: number, touchend?: number, saved?: Position) {
    if (!book || busy || chapter < 0 || chapter >= book.chapters.length) return;
    const sample = beginSample(chapter === position.chapter ? 'page' : 'chapter', touchend);
    busy = true;
    status('正在读取…');
    try {
      if (!pages.length || position.chapter !== chapter) {
        chapterText = (await book.load(chapter)) || '本节没有可显示的文字，请翻到下一节。';
        pages = pageStarts(chapterText, prefs.pageLimit);
      }
      position = { chapter, page: page < 0 ? pages.length - 1 : Math.min(page, pages.length - 1) };
      if (saved && typeof saved.offset === 'number' && isFinite(saved.offset)) seek(saved.offset);
      else if (saved && page > 0 && prefs.pageLimit !== 1300) {
        // Legacy progress only stored a page number at the original limit.
        const old = pageStarts(chapterText, 1300);
        seek(old[Math.min(page, old.length - 1)]);
      } else position.offset = pages[position.page];
      display('reader');
      renderPage();
      restorePosition();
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
      for (let i = 0; i < book.chapters.length; i++) {
        const label = (i + 1) + ' / ' + book.chapters.length + ' · ' + book.chapters[i];
        chapterMenu.add(new Option(label, String(i)));
      }
      const saved = read<Position>(key, { chapter: 0, page: 0 });
      const chapter = Math.max(0, Math.min(Math.floor(saved.chapter) || 0, book.chapters.length - 1));
      busy = false;
      await navigate(chapter, Math.max(0, Math.floor(saved.page) || 0), undefined, saved);
    } catch (error) {
      book = null;
      status('请使用无 DRM 的文字 EPUB。' + String(error));
    } finally { busy = false; }
  }

  function shelf() {
    if (busy) return;
    rememberPosition();
    book = null;
    chapterText = '';
    anchors.length = 0;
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
  bindFastTap(byId('back'), shelf);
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
    else if (!event.repeat && (event.key === 'a' || event.keyCode === 65)) toggleLayer('ruby');
    else if (!event.repeat && (event.key === 's' || event.keyCode === 83)) toggleLayer('showFreq');
    else if (!event.repeat && (event.key === 'd' || event.keyCode === 68)) toggleLayer('showKnown');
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

  let readingTop = 0;
  let merged = false;
  function settings() {
    if (busy) return;
    rememberPosition();
    readingTop = window.pageYOffset;
    merged = false;
    display('preferences');
    input('size').value = String(prefs.size);
    input('page-limit').value = String(prefs.pageLimit);
    input('level').value = String(prefs.level);
    syncLayers();
    preview();
  }
  bindFastTap(byId('settings'), settings);
  bindFastTap(byId('reader-settings'), settings);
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
      merged = true;
      preview();
      status('已合并 ' + valid.length + ' 条。');
    } catch (_) { status('没有有效词条，原词书保持不变。'); }
  };
  bindFastTap(byId('done'), () => {
    const oldLevel = prefs.level;
    const oldLimit = prefs.pageLimit;
    prefs.pageLimit = pageLimit(Number(input('page-limit').value));
    prefs.size = Number(input('size').value);
    prefs.level = Number(input('level').value);
    prefs.ruby = input('ruby').checked;
    prefs.showFreq = input('pref-freq').checked;
    prefs.showKnown = input('pref-known').checked;
    syncLayers();
    save('preferences', prefs);
    if (book && pages.length) {
      display('reader');
      if (oldLimit !== prefs.pageLimit) {
        pages = pageStarts(chapterText, prefs.pageLimit);
        seek(position.offset || 0);
        renderPage();
        restorePosition();
        return;
      }
      // A merge can change token normalization. Layer and font preferences
      // alone should keep the entire reading page, including word identities.
      if (merged) renderPage();
      else {
        const content = byId('content');
        content.style.fontSize = prefs.size + 'px';
        if (oldLevel !== prefs.level) {
          const tokens = content.querySelectorAll('span[data-word]');
          for (let i = 0; i < tokens.length; i++) {
            paintWord(tokens[i] as HTMLElement, tokens[i].getAttribute('data-word')!);
          }
        }
        layoutGlosses();
      }
      restoreScroll(readingTop);
    } else shelf();
  });
  syncLayers();
  shelf();
}
