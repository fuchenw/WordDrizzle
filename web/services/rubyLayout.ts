const pending = new WeakSet<Document>();
const bound = new WeakSet<HTMLElement>();
const links = new WeakMap<Element, Set<Element>>();

export function scheduleRubyLayout(doc: Document, hovered: { current: string | null }) {
  const view = doc.defaultView;
  if (!view || pending.has(doc)) return;
  if (!bound.has(doc.body)) {
    bound.add(doc.body);
    for (const type of ['mouseover', 'mouseout'])
      doc.body.addEventListener(type, (event) => {
        const word = (event.target as Element)?.closest<HTMLElement>('.dialect-word');
        if (!word || word.contains((event as MouseEvent).relatedTarget as Node)) return;
        const active = type === 'mouseover';
        hovered.current = active ? word.dataset.word : null;
        const rt = word.lastElementChild;
        if (!rt?.classList.contains('dialect-rt')) return;
        rt.classList.toggle('dialect-rt-active', active);
        links.get(rt)?.forEach((other) => other.classList.toggle('dialect-rt-muted', active));
      });
  }
  pending.add(doc);
  view.requestAnimationFrame(() => {
    pending.delete(doc);
    if (!doc.defaultView || doc.body.classList.contains('hide-ruby')) return;
    const items = Array.from(doc.querySelectorAll('.dialect-rt'), (rt) => {
      links.set(rt, new Set());
      return { rt, rect: rt.getBoundingClientRect() };
    });
    items.forEach(({ rt, rect: a }, i) => {
      for (let j = i - 1; j >= Math.max(0, i - 2); j--) {
        const { rt: other, rect: b } = items[j];
        if (a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top) {
          links.get(rt).add(other);
          links.get(other).add(rt);
        }
      }
      rt.classList.toggle('dialect-rt-overlap', links.get(rt).size > 0);
    });
  });
}
