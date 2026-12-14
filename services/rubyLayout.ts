export const scheduleRubyLayout = (doc: Document, hoveredWordRef: { current: string | null }) => {
  const view = doc.defaultView;
  if (!view) return;
  const run = () => {
    const rts = Array.from(doc.querySelectorAll('.dialect-rt')) as HTMLElement[];
    rts.forEach((rt, index) => {
      rt.dataset.rtId = String(index);
      rt.dataset.overlapWith = '';
      rt.dataset.overlapFrom = '';
      rt.classList.remove('dialect-rt-overlap', 'dialect-rt-muted', 'dialect-rt-active');
    });
    const hideRuby = doc.body.classList.contains('hide-ruby');
    const items = rts
      .map((rt) => ({ rt, rect: rt.getBoundingClientRect() }))
      .filter((item) => item.rect.width > 0 && item.rect.height > 0);
    const overlaps = (a: DOMRect, b: DOMRect) =>
      a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top;
    const relations = new Map<string, Set<string>>();
    const addRelation = (a?: string, b?: string) => {
      if (!a || !b) return;
      if (!relations.has(a)) relations.set(a, new Set());
      relations.get(a)?.add(b);
    };
    if (!hideRuby) {
      items.forEach((item, index) => {
        const prev = items[index - 1];
        const prevPrev = items[index - 2];
        if (prev && overlaps(item.rect, prev.rect)) {
          const overlapWith = prev.rt.dataset.rtId;
          if (overlapWith) {
            item.rt.dataset.overlapWith = overlapWith;
            item.rt.classList.add('dialect-rt-overlap');
            addRelation(item.rt.dataset.rtId, overlapWith);
            addRelation(overlapWith, item.rt.dataset.rtId);
          }
          return;
        }
        if (prevPrev && overlaps(item.rect, prevPrev.rect)) {
          const overlapWith = prevPrev.rt.dataset.rtId;
          if (overlapWith) {
            item.rt.dataset.overlapWith = overlapWith;
            item.rt.classList.add('dialect-rt-overlap');
            addRelation(item.rt.dataset.rtId, overlapWith);
            addRelation(overlapWith, item.rt.dataset.rtId);
          }
        }
      });
      rts.forEach((rt) => {
        const id = rt.dataset.rtId;
        if (!id) return;
        const related = relations.get(id);
        if (!related || related.size === 0) return;
        rt.dataset.overlapFrom = Array.from(related).join(',');
      });
    }
    const words = Array.from(doc.querySelectorAll('.dialect-word')) as HTMLElement[];
    words.forEach((word) => {
      if (word.dataset.hoverBound === '1') return;
      word.dataset.hoverBound = '1';
      word.addEventListener('mouseenter', () => {
        hoveredWordRef.current = word.dataset.word || null;
        const rt = word.querySelector('.dialect-rt') as HTMLElement | null;
        if (!rt) return;
        rt.classList.add('dialect-rt-active');
        const overlapWith = rt.dataset.overlapWith;
        if (overlapWith) {
          const other = doc.querySelector(
            `.dialect-rt[data-rt-id="${overlapWith}"]`
          ) as HTMLElement | null;
          other?.classList.add('dialect-rt-muted');
        }
        const overlapFrom = rt.dataset.overlapFrom;
        if (overlapFrom) {
          overlapFrom.split(',').forEach((id) => {
            const trimmed = id.trim();
            if (!trimmed) return;
            const other = doc.querySelector(
              `.dialect-rt[data-rt-id="${trimmed}"]`
            ) as HTMLElement | null;
            other?.classList.add('dialect-rt-muted');
          });
        }
      });
      word.addEventListener('mouseleave', () => {
        if (hoveredWordRef.current === word.dataset.word) {
          hoveredWordRef.current = null;
        }
        const rt = word.querySelector('.dialect-rt') as HTMLElement | null;
        if (!rt) return;
        rt.classList.remove('dialect-rt-active');
        const overlapWith = rt.dataset.overlapWith;
        if (overlapWith) {
          const other = doc.querySelector(
            `.dialect-rt[data-rt-id="${overlapWith}"]`
          ) as HTMLElement | null;
          other?.classList.remove('dialect-rt-muted');
        }
        const overlapFrom = rt.dataset.overlapFrom;
        if (overlapFrom) {
          overlapFrom.split(',').forEach((id) => {
            const trimmed = id.trim();
            if (!trimmed) return;
            const other = doc.querySelector(
              `.dialect-rt[data-rt-id="${trimmed}"]`
            ) as HTMLElement | null;
            other?.classList.remove('dialect-rt-muted');
          });
        }
      });
    });
  };
  if (view.requestAnimationFrame) {
    view.requestAnimationFrame(() => view.requestAnimationFrame(run));
  } else {
    window.setTimeout(run, 0);
  }
};
