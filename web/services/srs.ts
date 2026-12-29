import { VocabWord, KnownWordStatus } from '../types';
export const interval = (rating: KnownWordStatus, count = 0) =>
  ([0, 43200, 172800, 518400, 1296000][Number(rating)] || 0) * (count >= 3 ? 0.5 : 1);
export function overdue(w: VocabWord, now = Date.now() / 1000) {
  const delay = interval(w.rating, w.lookupCount);
  return delay ? now - (Math.max(0, w.updatedAt ?? w.addedDate) / 1000 + delay) : -1;
}
