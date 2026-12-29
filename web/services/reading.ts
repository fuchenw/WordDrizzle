import { useEffect, useRef } from 'react';
import { db } from './db';
import { day } from './stats';

// Anonymous Web source. Never send a filename or a synthetic reading position.
const anonymous = '0'.repeat(64);
export function readingClock(
  write: (date: string, seconds: number, chars: number) => void,
  initiallyVisible: boolean
) {
  let last = Date.now(),
    cursor = last,
    chars = 0,
    visible = initiallyVisible;
  let remainder = 0;
  const flush = () => {
    const now = Date.now(),
      end = Math.min(now, last + 120000);
    while (visible && cursor < end) {
      const date = new Date(cursor);
      const stop = Math.min(end, new Date(date.getFullYear(), date.getMonth(), date.getDate() + 1).getTime());
      const elapsed = stop - cursor + remainder;
      const duration_sec = Math.floor(elapsed / 1000);
      remainder = elapsed % 1000;
      if (duration_sec) {
        write(day(date), duration_sec, chars);
        chars = 0;
      }
      cursor = stop;
    }
    cursor = now;
  };
  const interact = (n = 0) => {
    if (!visible) return;
    if (Date.now() - last > 120000) flush();
    last = Date.now();
    chars += n;
  };
  return {
    flush,
    interact,
    visibility: (next: boolean) => {
      flush();
      visible = next;
      if (visible) last = Date.now();
    }
  };
}

export function useReading() {
  const activity = useRef((chars = 0) => {});
  useEffect(() => {
    // Append immutable intervals. Updating a previously exported daily total
    // would break v2 history replay. Stats folds these rows by local day.
    const clock = readingClock((date_key, duration_sec, chars_read) => {
      void db.readingSessions.add({
        book_id: anonymous,
        date_key,
        duration_sec,
        chars_read
      } as import('./nativeSync').ReadingSessionRow);
    }, !document.hidden);
    activity.current = clock.interact;
    const change = () => clock.visibility(!document.hidden);
    const flush = clock.flush;
    document.addEventListener('visibilitychange', change);
    window.addEventListener('pagehide', flush);
    const timer = setInterval(flush, 60000);
    return () => {
      clearInterval(timer);
      document.removeEventListener('visibilitychange', change);
      window.removeEventListener('pagehide', flush);
      flush();
    };
  }, []);
  return activity;
}
